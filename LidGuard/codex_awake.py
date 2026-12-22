"""Combine task events, the manual timer and the unplug timer into one lease."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import select
import stat
import subprocess
import sys
import tempfile
import time
from contextlib import ExitStack, contextmanager

ROOT = Path.home() / 'Library/Application Support/Codex-Amphetamine'
SERVICE = Path('/private/var/run/local.yongza.CodexLidGuard')
HELPER = '/Library/PrivilegedHelperTools/local.yongza.CodexLidGuard'
_READ_LID = object()
GRACE = 20 * 60
REFRESH = 60
EVENTS = ('UserPromptSubmit', 'Stop', 'Interrupt', 'SessionEnd')
PROGRESS = ('PreToolUse', 'PostToolUse')
WORKER_VERSION = 20
# Each tool's first event starts or refreshes its current turn.
PROVIDER_EVENTS = {
    'codex': EVENTS + PROGRESS,
    'claude': ('UserPromptSubmit', 'Stop', 'StopFailure', 'SessionEnd', 'Interrupt') + PROGRESS,
    'gemini': ('BeforeAgent', 'AfterAgent', 'SessionEnd'),
    'antigravity': ('PreInvocation', 'Stop'),
}
HOSTS = {
    'codex': ('codex', 'codex-cli', 'chatgpt', 'codex-app-server'),
    'claude': ('claude', 'claude-code'),
    'gemini': ('gemini', 'gemini-cli'),
    'antigravity': ('antigravity', 'antigravity helper (plugin)', 'antigravity ide',
                    'antigravity ide helper (plugin)', 'language_server_macos_arm',
                    'language_server_macos_x64', 'agy'),
}
INACTIVITY_LIMIT = 2 * 60 * 60


def grace_seconds(state):
    minutes = state.get('graceMinutes')
    return minutes * 60 if type(minutes) is int and 0 <= minutes <= 1440 else GRACE


def start_grace(state, now):
    duration = grace_seconds(state)
    state['until'] = now + duration if duration else 0


def helper_flag(name):
    """Consult the installed helper in read-only mode. Unknown is never an edge."""
    try:
        report = subprocess.check_output([HELPER, '--check'], text=True, timeout=0.5,
                                         stderr=subprocess.DEVNULL)
        fields = dict(field.split('=', 1) for field in report.split())
        return {'0': False, '1': True}.get(fields.get(name))
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def lid_closed():
    return helper_flag('lid')


def external_power():
    return helper_flag('externalPower')


def service_status():
    try:
        state, stamp = (SERVICE / 'status').read_text().strip().split()
        return state if -1 < time.time() - int(stamp) < 25 else 'stale'
    except (OSError, ValueError):
        return 'unavailable'


def key(value):
    return hashlib.sha256(value.encode()).hexdigest()[:32]


def owner(provider='codex'):
    """Skip the hook shell. A generic node process isn't a reliable owner."""
    pid = os.getppid()
    for _ in range(5):
        if pid <= 1:
            break
        ps = subprocess.run(['/bin/ps', '-p', str(pid), '-o', 'ppid=,comm='],
                            capture_output=True, text=True, timeout=0.4)
        parts = ps.stdout.strip().split(None, 1)
        if len(parts) != 2:
            break
        if Path(parts[1]).name.lower() in HOSTS[provider]:
            return pid
        pid = int(parts[0])
    return None


def live(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def action_name(event, provider):
    return event.get('hookEventName' if provider == 'antigravity' else 'hook_event_name')


def processes(pids):
    """Compare process start + executable, without reading command arguments."""
    if not pids:
        return {}
    try:
        result = subprocess.run(['/bin/ps', '-p', ','.join(map(str, pids)),
                                 '-o', 'pid=,lstart=,comm='], text=True,
                                env={'LC_ALL': 'C', 'TZ': 'UTC'}, capture_output=True, timeout=.4)
        rows = (line.strip().split(None, 1) for line in result.stdout.splitlines())
        return {int(pid): key(identity) for pid, identity in rows}
    except (ValueError, OSError, subprocess.SubprocessError):
        return {}


def renew(job, now):
    job.update(lastActivity=now, expires=now + INACTIVITY_LIMIT)


def remember_finish(state, chat, job):
    # A Stop (or manual finish) can race a scan taken outside events.lock.
    if state.get('codexHistoryEnabled') and job.get('provider', 'codex') == 'codex':
        finished = state.setdefault('codexFinished', [])
        token = chat + ':' + job['turn']
        if token not in finished:
            finished.append(token)
            del finished[:-256]


def record(state, now, provider, event, pid, identities):
    """A progress event must match an existing, unexpired turn."""
    active = state['active']
    checks = state.setdefault('checks', {})
    action = action_name(event, provider)
    events = PROVIDER_EVENTS[provider]
    if provider == 'antigravity':
        session, turn = event.get('conversationId'), event.get('turnId')
    else:
        session, turn = event.get('session_id'), event.get('turn_id')
        if provider == 'claude':
            turn = event.get('prompt_id') or turn
    if action not in events or not isinstance(session, str) or not session:
        return
    if turn is not None and not isinstance(turn, str):
        return
    scope = '' if provider == 'codex' else provider + '\0'
    chat = key(scope + session)
    current = active.get(chat)
    matching = bool(turn and current and current.get('turn') == key(scope + turn))
    recovered = current.get('recovered') if current else None
    if provider == 'codex' and state.get('codexHistoryEnabled'):
        if event.get('agent_id') or (turn and chat + ':' + key(turn) in state.get('codexFinished', [])):
            return
        # The first callbacks after recovery may belong to different turns
        # in either order. Only a matching end retires the recovered one.
        if recovered and turn and recovered['turn'] == key(turn):
            if action in PROGRESS:
                renew(recovered, now)
            elif action != events[0]:
                remember_finish(state, chat, recovered)
                current.pop('recovered')
            return
    if action in PROGRESS:
        if matching and not current.get('sessionOnly') and not event.get('agent_id'):
            renew(current, now)
        return
    if action == events[0]:
        job = {'provider': provider, 'pid': pid, 'observedStart': True,
               'turn': key(scope + turn) if turn else os.urandom(16).hex()}
        if provider == 'codex':
            job['hookStart'] = now
            if current and current.get('historyStart') and not matching:
                job['recovered'] = current
            elif recovered:
                job['recovered'] = recovered
        if not turn:
            job['sessionOnly'] = True
        if pid in identities:
            job['process'] = identities[pid]
        renew(job, now)
        active[chat] = job
        if checks.get(provider) != 'verified':
            checks[provider] = 'started'
        return
    if not current:
        if provider == 'codex' and turn:
            remember_finish(state, chat, {'turn': key(turn)})
        return
    if not (matching or (action == 'SessionEnd' and not turn)
            or current.get('sessionOnly') or (provider != 'codex' and not turn)):
        return
    background = action == 'Stop' and (
        (provider == 'antigravity' and event.get('fullyIdle') is False) or
        (provider == 'claude' and isinstance(event.get('background_tasks'), list)
         and bool(event['background_tasks'])))
    if background:
        renew(current, now)
        return
    if provider == 'codex' and turn and current.get('sessionOnly'):
        remember_finish(state, chat, {'turn': key(turn)})
    remember_finish(state, chat, current)
    del active[chat]
    if recovered and recovered['expires'] > now and action != 'SessionEnd':
        active[chat] = recovered
    if (current.get('observedStart') and action in ('Stop', 'AfterAgent')
            and (matching or (current.get('sessionOnly') and not turn))):
        checks[provider] = 'verified'


def merge_history(state, now, history, ended):
    """Recover only concrete turns. History never proves that hooks ran."""
    status, events = history
    active = state['active']
    seen = set()
    for session, (turn, start, last, finish, _) in events.items():
        chat, token = key(session), key(turn)
        seen.add(chat)
        current = active.get(chat)
        matching = current and current['turn'] == token
        recovered = current.get('recovered') if current else None
        if recovered and recovered['turn'] == token:
            if finish is not None:
                remember_finish(state, chat, recovered)
                current.pop('recovered')
            elif last > recovered['lastActivity']:
                renew(recovered, last)
            continue
        if current and current.get('sessionOnly'):
            submitted = current.get('hookStart', current['lastActivity'])
            matching = start >= submitted - 5 and (finish is None or finish >= submitted)
            if matching:
                current['turn'] = token
        if matching and recovered and start >= recovered['historyStart']:
            current.pop('recovered')
        if finish is not None:
            # A later completed turn in the same session is conclusive when
            # the prior recovered turn's Stop was missed. Never use this
            # shortcut to retire a newer live hook received during the read.
            if matching or (current and 'historyStart' in current and start > current['historyStart']):
                remember_finish(state, chat, current)
                del active[chat]
                ended.append(min(finish, now))
            continue
        if chat + ':' + token in state.get('codexFinished', []) or last + INACTIVITY_LIMIT <= now:
            continue
        if matching:
            # Keep the hook's owner, observedStart and optional session-only
            # semantics. Reading a file never advances the expiry to "now".
            if last > current['lastActivity']:
                renew(current, last)
            continue
        if current:
            if start <= current.get('hookStart', current.get('historyStart', current['lastActivity'])):
                continue
            remember_finish(state, chat, current)
        job = {'provider': 'codex', 'turn': token, 'historyStart': start, 'pid': None}
        renew(job, last)
        active[chat] = job
    if status == 'ok' and any(job.get('historyStart') and chat not in seen
                              for chat, job in active.items()):
        status = 'partial'
    state.update(codexHistory=status, codexHistoryAt=now)


def update(state, now, event=None, pid=None, provider='codex', *, closed=_READ_LID, history=None):
    """Return time to the next check. A timer tick never renews a task."""
    if closed is _READ_LID:
        closed = lid_closed()
    active = state.setdefault('active', {})
    initial_count = len(active)
    disabled = state.get('disabledProviders', [])
    pids = {job.get('pid') for job in active.values()} | {pid}
    identities = processes({p for p in pids if type(p) is int and p > 1})
    ended = []
    for chat, job in list(active.items()):
        # Assign the migration deadline once, under events.lock. Old
        # background jobs may already have a shorter deadline.
        if 'expires' not in job:
            renew(job, now)
        job.setdefault('lastActivity', job['expires'] - INACTIVITY_LIMIT)
        if job.get('recovered') and job['recovered']['expires'] <= now:
            job.pop('recovered')
        owner_pid = job.get('pid')
        identity = identities.get(owner_pid)
        if identity:
            job.setdefault('process', identity)
        if now >= job['expires']:
            ended.append(job['expires'])
        elif (job.get('provider', 'codex') in disabled or
              (owner_pid and (not live(owner_pid) or
                              (identity and identity != job['process'])))):
            ended.append(now)
        else:
            continue
        if job.get('recovered') and 'codex' not in disabled:
            active[chat] = job['recovered']
        else:
            del active[chat]
    if event and provider not in disabled:
        record(state, now, provider, event, pid, identities)
    if history is not None and state.get('codexHistoryEnabled') and 'codex' not in disabled:
        merge_history(state, now, history, ended)
    if active or closed is not True:
        state['until'] = 0
    elif initial_count:
        # A sleeping Mac can miss many ticks. Count from the actual deadline
        # instead of starting the full delay again when it wakes.
        start_grace(state, max(ended) if len(ended) == initial_count else now)
        if state['until'] <= now:
            state['until'] = 0
    manual = state.get('manualUntil', 0)
    if 0 < manual <= now:
        state['manualUntil'] = manual = 0
    unplug = state.get('unplugUntil', 0)
    # The menu observes power changes immediately. Recheck on worker ticks
    # too, in case the menu quit or missed a notification during sleep.
    if unplug and (unplug <= now or state.get('paused') or active or manual
                   or state.get('until', 0) > now or external_power() is True):
        state['unplugUntil'] = unplug = 0
    # Start times are optional display metadata, never inputs to a lease.
    if manual <= 0:
        state.pop('manualStartedAt', None)
    if not unplug:
        state.pop('unplugStartedAt', None)
    # A timed manual request can expire while an open-lid job remains active.
    # Wake at the first deadline even when another item keeps the worker alive.
    timers = [t - now for t in (state.get('until', 0), manual, unplug) if t > now]
    timers.extend(job['expires'] - now for job in active.values())
    if not timers and not active and manual != -1:
        return 0
    return min([REFRESH] + timers)


@contextmanager
def locked(read_only=False):
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (ROOT / 'events.lock').open('a+') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        path = ROOT / 'state.json'
        try:
            state = json.loads(path.read_text())
        except FileNotFoundError:
            state = {}
        if not isinstance(state, dict):
            raise ValueError('Invalid state')
        yield state
        if not read_only:
            save_state(state)


def save_state(state):
    """Called under events.lock, including during a settings transaction."""
    with tempfile.NamedTemporaryFile(mode='w', dir=ROOT, delete=False) as tmp:
        try:
            json.dump(state, tmp, separators=(',', ':'), allow_nan=False)
            tmp.flush()
            os.replace(tmp.name, ROOT/'state.json')
        except Exception:
            os.unlink(tmp.name)
            raise


def valid_request(info):
    uid = os.getuid()
    return (uid != 0 and info.st_uid == uid and stat.S_ISFIFO(info.st_mode)
            and stat.S_IMODE(info.st_mode) == 0o200)


def send(on):
    """Nonblocking writes, one byte only. No commands or data from chats."""
    try:
        fd = os.open(SERVICE/'request', os.O_WRONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        try:
            info = os.fstat(fd)
            if not valid_request(info):
                return False
            return os.write(fd, b'1' if on else b'0') == 1
        finally:
            os.close(fd)
    except OSError:
        return False


def ensure_worker():
    # The worker releases this lock while still holding events.lock when it exits.
    with (ROOT / 'worker.lock').open('a+') as guard:
        try:
            fcntl.flock(guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        subprocess.Popen([sys.executable, '-B', '-I', str(Path(__file__).resolve()), 'worker'],
                         cwd=str(ROOT), start_new_session=True, close_fds=True,
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL,
                         env={'HOME': str(Path.home()), 'PATH': '/usr/bin:/bin'})


def wants_lease(state, delay, closed):
    manual = state.get('manualUntil', 0)  # update() has just cleared expired timers.
    return bool(delay) and not state.get('paused') and (
        closed is True or manual == -1 or manual > 0 or state.get('unplugUntil', 0) > 0)


def signal_lease(state, delay, closed=_READ_LID):
    if closed is _READ_LID:
        closed = lid_closed()
    enabled = wants_lease(state, delay, closed)
    ok = send(enabled)
    state['backend'] = 'CodexLidGuard'
    state['last_signal'] = ('on' if enabled else 'off') if ok else 'failed'
    state['last_sent'] = time.time()
    return ok


def schedule(state, remaining):
    if remaining:
        ensure_worker()
    if state.get('worker') and remaining < REFRESH:
        # Wake a sleeping worker for a newly shortened deadline. No PID signal
        # or second timer process. A missed notification costs at most one tick.
        try:
            os.utime(ROOT / 'worker.lock', follow_symlinks=False)
        except OSError:
            pass


def worker(watch_deadlines=False, ready_fd=None):
    with (ROOT / 'worker.lock').open('a+') as guard, ExitStack() as resources:
        try:
            fcntl.flock(guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        queue = None
        if watch_deadlines and hasattr(select, 'kqueue'):
            try:
                queue = select.kqueue()
                resources.callback(queue.close)
                watch = select.kevent(guard, filter=select.KQ_FILTER_VNODE,
                                      flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR,
                                      fflags=select.KQ_NOTE_ATTRIB)
                queue.control([watch], 0, 0)
            except OSError:
                queue = None
        if ready_fd is not None:
            os.write(ready_fd, b'1')
            os.close(ready_fd)
        first_tick = True
        while True:
            with locked() as state:
                closed = lid_closed()
                now = time.time()
                had_work = bool(state.get('active'))
                delay = update(state, now, closed=closed)
                # Do not revoke the menu's brief pre-close request on an idle
                # heartbeat. A new worker and explicit lid events always sync.
                already_off = state.get('last_signal') == 'off' and not state.get('paused')
                skip = already_off and (
                    (not delay and not had_work) or
                    (not first_tick and state.get('active') and not wants_lease(state, delay, closed)))
                ok = skip or signal_lease(state, delay, closed)
                first_tick = False
                if not delay:
                    state.pop('worker', None)
                    state.pop('workerVersion', None)
                    fcntl.flock(guard, fcntl.LOCK_UN)
                    return
                state['worker'] = os.getpid()
                state['workerVersion'] = WORKER_VERSION
                if not ok:
                    delay = min(delay, 10)
            delay = min(delay, max(0, now + delay - time.time()))
            if queue is not None:
                try:
                    queue.control(None, 1, delay)
                    continue
                except OSError:
                    queue = None
            time.sleep(delay)


def hook(event, provider='codex'):
    action = action_name(event, provider)
    if action not in PROVIDER_EVENTS[provider]:
        return
    pid = None
    if action == PROVIDER_EVENTS[provider][0]:
        try:
            pid = owner(provider)
        except (OSError, ValueError, subprocess.SubprocessError):
            pass
    with locked() as state:
        had_work = bool(state.get('active'))
        closed = lid_closed()
        remaining = update(state, time.time(), event, pid, provider, closed=closed)
        if remaining:
            # A sleeping worker may have sent the opposite signal already.
            expected = 'on' if wants_lease(state, remaining, closed) else 'off'
            if state.get('worker') and state.get('last_signal') != expected and not state.get('paused'):
                signal_lease(state, remaining, closed)
        elif had_work:
            signal_lease(state, 0, closed)
        schedule(state, remaining)


def control(command):
    """Change one setting under the event lock and refresh the combined lease."""
    action, _, value = command.partition('-')
    with locked(read_only=command == 'restore-manual') as state:
        now = time.time()
        if command == 'restore-manual':
            until = state.get('manualUntil', 0)
            if not state.get('paused') and (until == -1 or until > now):
                ensure_worker()
            return True
        if command == 'sync-lid':
            # The menu sends an edge, never a cached lid value. Sample below
            # under the same lock as the latest hooks and manual controls.
            pass
        elif command in ('pause', 'resume'):
            state['paused'] = command == 'pause'
        elif action == 'grace':
            if not (value.isascii() and value.isdecimal() and int(value) <= 1440):
                raise ValueError('Expected 0-1440 minutes')
            # Recompute from the last actual finish, even for legacy states.
            # A completed wait must never restart just because a setting changed.
            until = state.get('until', 0)
            minutes = int(value)
            if until > now:
                deadline = until - grace_seconds(state) + minutes * 60
                state['until'] = deadline if minutes and deadline > now else 0
            state['graceMinutes'] = minutes
            if until <= now and not state.get('active'):
                # No automatic lease to change, including a concurrent Stop
                # that already released it. Keep any manual lease untouched.
                return True
        elif action == 'unplug':
            if value == 'stop':
                if not state.get('unplugUntil'):
                    return True  # A task or manual timer already took over.
                state['unplugUntil'] = 0
            elif value in ('10', '20', '30'):
                # Never extend on a repeated edge, or displace work that
                # arrived while the menu was launching this command.
                manual = state.get('manualUntil', 0)
                if (state.get('paused') or state.get('active') or state.get('until', 0) > now
                        or manual == -1 or manual > now or state.get('unplugUntil', 0) > now
                        or external_power() is not False):
                    return True
                state.update(unplugStartedAt=now, unplugUntil=now + int(value) * 60)
            else:
                raise ValueError('Expected 10, 20, 30 minutes or stop')
        elif action == 'manual':
            if value == 'unlimited':
                state['manualUntil'] = -1
            elif value == 'extend':
                until = state.get('manualUntil', 0)
                if until != -1:
                    if until <= now:
                        state['manualStartedAt'] = now
                    state['manualUntil'] = max(until, now + 3600)
            elif value in ('add-30', 'add-60'):
                # Use the locked deadline, never rounded minutes from the menu.
                until = state.get('manualUntil', 0)
                limit = now + 1440 * 60
                if not state.get('paused') and now < until < limit:
                    state['manualUntil'] = min(until + int(value[4:]) * 60, limit)
            elif value == 'stop':
                state['manualUntil'] = 0
            elif value.isascii() and value.isdecimal() and 1 <= int(value) <= 1440:
                state.update(manualStartedAt=now, manualUntil=now + int(value) * 60)
            else:
                raise ValueError('Expected 1-1440 minutes, unlimited or stop')
        elif action in ('enable', 'disable') and value in PROVIDER_EVENTS:
            disabled = set(state.get('disabledProviders', []))
            if action == 'enable':
                disabled.discard(value)
            else:
                disabled.add(value)
            state['disabledProviders'] = sorted(disabled)
        else:
            raise ValueError('Unknown command')
        closed = lid_closed()
        remaining = update(state, time.time(), closed=closed)
        schedule(state, remaining)
        ok = signal_lease(state, remaining, closed)
        if not ok and (command == 'resume' or (action in ('manual', 'unplug') and value != 'stop')):
            raise RuntimeError('Service unavailable')
        return ok


def work_token(active):
    return key('\n'.join(chat + ':' + active[chat]['turn'] for chat in sorted(active)))


def finish_confirmed(snapshot, now):
    """Retire only the exact turns the owner confirmed in the menu."""
    with locked() as state:
        active = state.get('active', {})
        if not active or work_token(active) != snapshot:
            raise RuntimeError('Work changed while the confirmation was open')
        closed = lid_closed()
        for chat, job in active.items():
            remember_finish(state, chat, job)
            if job.get('recovered'):
                remember_finish(state, chat, job['recovered'])
        active.clear()
        if closed is True:
            start_grace(state, now)
        remaining = update(state, now, closed=closed)
        signal_lease(state, remaining, closed)
        schedule(state, remaining)


def settings_message(locale):
    # Hooks run in the calling tool's environment, outside the app bundle.
    parts = locale.lower().split('.')[0].replace('_', '-').split('-')
    if parts[0] == 'ko':
        return 'KEEP MOVING AND CODE ON 설정을 확인해 주세요.'
    if parts[0] == 'ja':
        return 'KEEP MOVING AND CODE ON の設定を確認してください。'
    if parts[0] == 'zh':
        if 'hant' in parts or ('hans' not in parts and {'tw', 'hk', 'mo'}.intersection(parts)):
            return '請檢查 KEEP MOVING AND CODE ON 的設定。'
        return '请检查 KEEP MOVING AND CODE ON 的设置。'
    return 'Check KEEP MOVING AND CODE ON settings.'


if __name__ == '__main__':
    os.umask(0o077)
    if sys.argv[1:] == ['worker']:
        ready = os.environ.pop('KMC_ADOPT_FD', None)
        worker(watch_deadlines=True, ready_fd=int(ready) if ready else None)
    elif len(sys.argv) == 2 and sys.argv[1].startswith('finish-'):
        finish_confirmed(sys.argv[1][7:], time.time())
    elif sys.argv[1:] == ['status']:
        result = {'service': service_status(), 'grace_seconds': GRACE}
        if (ROOT / 'state.json').exists():
            s = json.loads((ROOT / 'state.json').read_text())
            update(s, time.time())
            result.update(grace_seconds=grace_seconds(s),
                          active_count=len(s.get('active', {})),
                          remaining_seconds=max(0, round(s.get('until', 0)-time.time())),
                          manualUntil=s.get('manualUntil', 0),
                          unplugUntil=s.get('unplugUntil', 0),
                          disabledProviders=s.get('disabledProviders', []),
                          worker_running=bool(s.get('worker') and live(s['worker'])),
                          last_signal=s.get('last_signal'), backend=s.get('backend'),
                          paused=s.get('paused', False))
        print(json.dumps(result))
    elif not sys.argv[1:] or (len(sys.argv) == 2 and sys.argv[1].startswith('provider-')):
        provider = sys.argv[1][9:] if sys.argv[1:] else 'codex'
        if provider not in PROVIDER_EVENTS:
            sys.exit('Unknown provider')
        response = {}
        try:
            payload = json.load(sys.stdin)
            if provider == 'antigravity' and action_name(payload, provider) == 'Stop':
                # Let the loop stop, regardless of our separate power lease.
                response['decision'] = 'stop'
            hook(payload, provider)
        except (OSError, ValueError, TypeError, AttributeError, subprocess.SubprocessError):
            if provider != 'antigravity':
                locale = os.environ.get('LC_ALL') or os.environ.get('LANG', '')
                response['systemMessage'] = settings_message(locale)
        print(json.dumps(response))
    elif len(sys.argv) == 2:
        try:
            if not control(sys.argv[1]):
                sys.exit('Service unavailable')
        except (ValueError, RuntimeError) as error:
            sys.exit(str(error))
    else:
        sys.exit('Expected one command')
