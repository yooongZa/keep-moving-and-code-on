"""Combine coding tool events and the manual timer into one lid guard lease."""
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
# Each tool's first event starts or refreshes its current turn.
PROVIDER_EVENTS = {
    'codex': EVENTS,
    'claude': ('UserPromptSubmit', 'Stop', 'StopFailure', 'SessionEnd', 'Interrupt'),
    'gemini': ('BeforeAgent', 'AfterAgent', 'SessionEnd'),
    'antigravity': ('PreInvocation', 'Stop'),
}
HOSTS = {
    'codex': ('codex', 'codex-cli', 'chatgpt', 'codex-app-server'),
    'claude': ('claude', 'claude-code'),
    'gemini': ('gemini', 'gemini-cli'),
    'antigravity': ('antigravity', 'antigravity helper (plugin)', 'language_server_macos_arm',
                    'language_server_macos_x64', 'agy'),
}
UNOWNED_TIMEOUT = 2 * 60 * 60


def grace_seconds(state):
    minutes = state.get('graceMinutes')
    return minutes * 60 if type(minutes) is int and 0 <= minutes <= 1440 else GRACE


def start_grace(state, now):
    duration = grace_seconds(state)
    state['until'] = now + duration if duration else 0


def lid_closed():
    """Consult the installed helper in read-only mode. Unknown is not closed."""
    try:
        report = subprocess.check_output([HELPER, '--check'], text=True, timeout=0.5,
                                         stderr=subprocess.DEVNULL)
        fields = dict(field.split('=', 1) for field in report.split())
        return {'0': False, '1': True}.get(fields.get('lid'))
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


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


def record(active, now, provider, event, pid):
    """Use one turn per tool and conversation. Keep old Codex keys compatible."""
    action = action_name(event, provider)
    events = PROVIDER_EVENTS[provider]
    if provider == 'antigravity':
        session, turn = event.get('conversationId'), event.get('turnId')
    else:
        session, turn = event.get('session_id'), event.get('turn_id')
    if action not in events or not isinstance(session, str) or not session:
        return
    if turn is not None and not isinstance(turn, str):
        return
    scope = '' if provider == 'codex' else provider + '\0'
    chat = key(scope + session)
    background = action == 'Stop' and (
        (provider == 'antigravity' and event.get('fullyIdle') is False) or
        (provider == 'claude' and isinstance(event.get('background_tasks'), list)
         and bool(event['background_tasks'])))
    if background and chat in active:
        # The agent loop ended, but commands are still running. A final Stop
        # may never arrive, even when the host remains alive.
        job = active[chat]
        if not turn or job.get('sessionOnly') or job['turn'] == key(scope + turn):
            job['expires'] = now + UNOWNED_TIMEOUT
    elif action == events[0] or background:
        job = {'provider': provider, 'pid': pid, 'turn': key(scope + (turn or ''))}
        if provider != 'codex':
            # Some hooks only identify the conversation. Still invalidate an
            # open confirmation dialog on a new prompt in that conversation.
            if not turn:
                job['turn'] = os.urandom(16).hex()
                job['sessionOnly'] = True
            if not pid or background:
                job['expires'] = now + UNOWNED_TIMEOUT
        active[chat] = job
    elif chat in active:
        job = active[chat]
        if (action == 'SessionEnd' or job['turn'] == key(scope + (turn or ''))
                or (provider != 'codex' and (not turn or job.get('sessionOnly')))):
            del active[chat]


def update(state, now, event=None, pid=None, provider='codex', *, closed=_READ_LID):
    """Return the next worker interval, independently of the actual sleep lease."""
    if closed is _READ_LID:
        closed = lid_closed()
    active = state.setdefault('active', {})
    had_work = bool(active)
    disabled = state.get('disabledProviders', [])
    for chat, job in list(active.items()):
        if (job.get('provider', 'codex') in disabled
                or ('expires' in job and now >= job['expires'])
                or (job.get('pid') and not live(job['pid']))):
            del active[chat]
    if event and provider not in disabled:
        record(active, now, provider, event, pid)
    if active or closed is not True:
        # A desk job must not start grace. Reopening also cancels an existing wait.
        state['until'] = 0
    elif had_work:
        start_grace(state, now)
    manual = state.get('manualUntil', 0)
    if 0 < manual <= now:
        state['manualUntil'] = manual = 0
    # A timed manual request can expire while an open-lid job remains active.
    # Wake at the first deadline even when another item keeps the worker alive.
    timers = [t - now for t in (state.get('until', 0), manual) if t > now]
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
        closed is True or manual == -1 or manual > 0)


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


def worker(watch_deadlines=False):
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
                    fcntl.flock(guard, fcntl.LOCK_UN)
                    return
                state['worker'] = os.getpid()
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
        elif action == 'manual':
            if value == 'unlimited':
                state['manualUntil'] = -1
            elif value == 'stop':
                state['manualUntil'] = 0
            elif value.isascii() and value.isdecimal() and 1 <= int(value) <= 1440:
                state['manualUntil'] = now + int(value) * 60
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
        if not ok and (command == 'resume' or (action == 'manual' and value != 'stop')):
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
        active.clear()
        if closed is True:
            start_grace(state, now)
        remaining = update(state, now, closed=closed)
        signal_lease(state, remaining, closed)
        schedule(state, remaining)


if __name__ == '__main__':
    os.umask(0o077)
    if sys.argv[1:] == ['worker']:
        worker(watch_deadlines=True)
    elif len(sys.argv) == 2 and sys.argv[1].startswith('finish-'):
        finish_confirmed(sys.argv[1][7:], time.time())
    elif sys.argv[1:] == ['status']:
        result = {'service': service_status(), 'grace_seconds': GRACE}
        if (ROOT / 'state.json').exists():
            s = json.loads((ROOT / 'state.json').read_text())
            result.update(grace_seconds=grace_seconds(s),
                          active_count=len(s.get('active', {})),
                          remaining_seconds=max(0, round(s.get('until', 0)-time.time())),
                          manualUntil=s.get('manualUntil', 0),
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
                response['systemMessage'] = ('KEEP MOVING AND CODE ON 설정을 확인해 주세요.'
                                             if locale.startswith('ko') else
                                             'Check KEEP MOVING AND CODE ON settings.')
        print(json.dumps(response))
    elif len(sys.argv) == 2:
        try:
            if not control(sys.argv[1]):
                sys.exit('Service unavailable')
        except (ValueError, RuntimeError) as error:
            sys.exit(str(error))
    else:
        sys.exit('Expected one command')
