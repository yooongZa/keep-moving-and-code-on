"""Run as the login user. Preserve chat state and timer across a worker swap."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import select
import shlex
import signal
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import codex_awake as bridge
import provider_config

TARGET = Path.home()/'.codex/hooks/codex_awake.py'
OLD = HERE.parent/'codex_awake.py'
NEW = HERE/'codex_awake.py'
LEGACY_SHA = 'fa828e4a6ef37f53bb79d77d2261c0c9237376927af44de863196156f4d91c0c'
HELPER = Path('/Library/PrivilegedHelperTools/local.yongza.CodexLidGuard')
SYSTEM_PLIST = Path('/Library/LaunchDaemons/local.yongza.CodexLidGuard.plist')
PY = sys.executable
PREVIOUS_SHA = 'e9d0990601d9ae77c645b3e191fb6e08038625dd4a5094747a21f2489c5e2246'
BUILD_13_SHA = 'a401c628095dbfb42e60a84c69c51dc1774ce34b9033694721a4b9d3023bdda1'
BUILD_14_SHA = '5d93820d8854ec26455cdb700924bc93cbc9285b144a6f629215a2b723838f12'


def require(cond, message):
    if not cond:
        raise RuntimeError(message)


def check_power_state(status, data, *, manual_timer):
    require(data.get('owner') == '1', 'No active console owner')
    # Only manual timer commands can coexist with an externally owned hold.
    external = manual_timer and status == 'preexisting' and data.get('SleepDisabled') == '1'
    require(status in ('idle', 'active', 'expired') or external, 'Service not ready: ' + status)


def check_service(*, manual_timer=False):
    for path in [HELPER, SYSTEM_PLIST, bridge.SERVICE, bridge.SERVICE/'status']:
        require(path.exists() and not path.is_symlink() and path.stat().st_uid == 0
                and path.stat().st_mode & 0o022 == 0, 'Missing or untrusted service file: ' + str(path))
    require(SYSTEM_PLIST.read_bytes() == (HERE/SYSTEM_PLIST.name).read_bytes(), 'LaunchDaemon differs')
    expected = {(HERE/'helper.sha256').read_text().strip()}
    legacy = HERE/'legacy-helper.sha256'
    if legacy.is_file():
        expected.update(legacy.read_text().split())
    require(hashlib.sha256(HELPER.read_bytes()).hexdigest() in expected, 'Installed helper differs')
    check_power_state(bridge.service_status(), machine(), manual_timer=manual_timer)
    require(bridge.valid_request((bridge.SERVICE/'request').lstat()), 'Inactive console user')


def machine():
    return dict(field.split('=', 1) for field in subprocess.check_output(
        [str(HELPER), '--check'], timeout=3, text=True).split())


def wait_state(status, disabled):
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        if bridge.service_status() == status and machine()['SleepDisabled'] == str(disabled):
            return
        time.sleep(.2)
    raise RuntimeError('Guard did not reach ' + status + ': ' + bridge.service_status())


def preflight():
    check_service()
    data = machine()
    require(data['owner']=='1' and data['thermalStop']=='0' and int(data['battery'])>=20,
            'Console owner, battery or thermal check failed')
    require(data['lid']=='0', 'Open the lid for the restore test')
    require(data['SleepDisabled']=='0' and bridge.service_status() != 'active', 'Pre-existing inhibition')
    require(TARGET.read_bytes() == OLD.read_bytes(), 'Only test before switching')
    require(bridge.send(True), 'Cannot issue test lease')
    try:
        wait_state('active', 1)
        time.sleep(2)
        wait_state('active', 1)
    finally:
        require(bridge.send(False), 'Cannot release test lease')
        wait_state('idle', 0)
    print('Verified actual SleepDisabled 0 -> 1 -> 0')


def check_hook():
    # Legacy source-tree migration only. The distributed app uses the bundled
    # bridge directly and never executes a script from the user's home.
    require(not TARGET.is_symlink() and TARGET.stat().st_uid == os.getuid(), 'Hook owner changed')
    require(hashlib.sha256(OLD.read_bytes()).hexdigest() == LEGACY_SHA, 'Original code changed')
    command = 'exec /usr/bin/python3 -I ' + shlex.quote(str(TARGET))
    hooks = json.loads((TARGET.parent.parent/'hooks.json').read_text())['hooks']
    for event in bridge.EVENTS:
        require(any(x.get('command') == command for item in hooks.get(event, [])
                    for x in item['hooks']), 'Missing hook: ' + event)


def check_worker(pid):
    if pid and bridge.live(pid):
        cmd = subprocess.check_output(['/bin/ps','-p',str(pid),'-o','args='], text=True, timeout=3)
        require(cmd.strip().endswith(' -I ' + str(TARGET) + ' worker'), 'Worker identity changed')
        uid = subprocess.check_output(['/bin/ps','-p',str(pid),'-o','uid='], text=True, timeout=3)
        require(int(uid.strip()) == os.getuid(), 'Worker owner changed')
        return True
    return False


def replace_hook(content):
    with tempfile.NamedTemporaryFile('wb', dir=TARGET.parent, delete=False) as fh:
        os.fchmod(fh.fileno(), 0o600)
        fh.write(content)
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(fh.name, TARGET)


def start_worker():
    subprocess.Popen([PY, '-B', '-I', str(TARGET), 'worker'], cwd=str(bridge.ROOT),
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        env={'HOME':str(Path.home()),'PATH':'/usr/bin:/bin'},start_new_session=True,close_fds=True)


def swap(previous, following):
    require(TARGET.read_bytes() == previous.read_bytes(), 'Refusing to overwrite another change')
    content = following.read_bytes()
    compile(content, str(TARGET), 'exec')
    with bridge.locked() as s:
        require(TARGET.read_bytes() == previous.read_bytes(), 'Hook changed while waiting')
        pid = s.get('worker')
        running = check_worker(pid)
        now = time.time()
        manual = s.get('manualUntil', 0)
        manual_on = manual == -1 or manual > now
        need_worker = bool(s.get('active')) or s.get('until', 0) > now or manual_on
        installing = following == NEW
        if installing and need_worker:
            require(not s.get('paused'), 'Pause is active')
            # Upgrades run with the lid open. Keep manual holds, but hand off
            # active tools to the new worker without holding the machine awake.
            require(bridge.lid_closed() is False, 'Open lid before replacing the worker')
            require(bridge.send(manual_on), 'Cannot reach service')
            wait_state('active' if manual_on else 'idle', int(manual_on))
            s['until'] = 0
            need_worker = bool(s.get('active')) or manual_on
            s['last_signal'] = 'on' if manual_on else 'off'
            s['last_sent'] = now
            s['backend'] = 'CodexLidGuard'
        if running:
            os.kill(pid, signal.SIGTERM)
            # The worker cannot be writing state here. The event lock is ours.
            with (bridge.ROOT/'worker.lock').open('a+') as lock:
                deadline = time.monotonic() + 3
                while True:
                    try:
                        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        break
                    except BlockingIOError:
                        require(time.monotonic() < deadline, 'Old worker still busy')
                        time.sleep(.05)
        try:
            replace_hook(content)
            s.pop('worker', None)
            if need_worker:
                start_worker()
        except Exception:
            if TARGET.read_bytes() == content:
                replace_hook(previous.read_bytes())
            if running and TARGET.read_bytes() == previous.read_bytes():
                start_worker()
            raise
    if need_worker:
        deadline = time.monotonic() + 6
        while time.monotonic() < deadline:
            new_state = json.loads((bridge.ROOT/'state.json').read_text())
            expected = 'off' if installing and not manual_on else 'on'
            if new_state.get('worker') != pid and new_state.get('worker') and new_state.get('last_signal') == expected:
                if check_worker(new_state['worker']):
                    return True
            time.sleep(.15)
        raise RuntimeError('No heartbeat from the replacement worker')
    return need_worker


def legacy_ac(enabled):
    """Use the configured Amphetamine trigger only between jobs, before migration."""
    bridge.ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (bridge.ROOT/'events.lock').open('a+') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if TARGET.read_bytes() != OLD.read_bytes():
            return
        path = bridge.ROOT/'state.json'
        state = json.loads(path.read_text()) if path.exists() else {}
        if state.get('active') or state.get('until', 0) > time.time() or state.get('paused'):
            return
        if not Path('/Applications/Amphetamine.app').is_dir():
            return
        # The legacy worker sends its last off under this same lock. Let it finish first.
        if enabled and state.get('worker') and bridge.live(state['worker']):
            raise RuntimeError('Waiting for the worker to release the legacy trigger')
        url = 'amphetamine://signal?name=Codex&state=' + ('on' if enabled else 'off')
        subprocess.run(['/usr/bin/open','-g','-a','/Applications/Amphetamine.app',url],
                       check=True, timeout=1.5)


def upgrade():
    if TARGET.read_bytes() == NEW.read_bytes():
        return
    previous = TARGET.read_bytes()
    require(hashlib.sha256(previous).hexdigest() in
            (PREVIOUS_SHA, BUILD_13_SHA, BUILD_14_SHA, provider_config.BUILD_17_SHA),
            'Unknown previous hook')
    check_service()
    data = machine()
    require(data['owner']=='1' and data['lid']=='0' and data['externalPower']=='1'
            and data['thermalStop']=='0' and int(data['battery'])>=20, 'Open lid and connect power')
    with tempfile.TemporaryDirectory() as temp:
        prior = Path(temp)/'previous.py'
        prior.write_bytes(previous)
        try:
            swap(prior, NEW)
        except Exception:
            if TARGET.read_bytes() == NEW.read_bytes():
                swap(NEW, prior)
            raise


def legacy_worker(pid):
    """Only retire our own verified older process holding this account's lock."""
    identity = bridge.processes({pid}).get(pid)
    require(identity, 'Cannot identify previous worker')
    cmd = subprocess.check_output(['/bin/ps', '-ww', '-p', str(pid), '-o', 'uid=,args='],
                                  text=True, timeout=2).strip()
    uid, args = cmd.split(None, 1)
    require(int(uid) == os.getuid(), 'Worker owner changed')
    if args.endswith(' -I ' + str(TARGET) + ' worker'):
        require(provider_config.known_legacy_script(Path.home()), 'Modified legacy script')
    else:
        require(args.endswith(' -I ' + str(NEW) + ' worker'), 'Worker identity changed')
    result = subprocess.run(['/usr/sbin/lsof', '-anP', '-p', str(pid), '-Fpf',
                             str(bridge.ROOT/'worker.lock')], capture_output=True, timeout=2)
    require(result.returncode == 0 and bridge.processes({pid}).get(pid) == identity,
            'Worker lock owner changed')


def start_checked():
    """Wait for the bundled worker to hold worker.lock before releasing events.lock."""
    read, write = os.pipe()
    child = None
    try:
        child = subprocess.Popen([PY, '-B', '-I', str(NEW), 'worker'], cwd=str(bridge.ROOT),
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            start_new_session=True, pass_fds=(write,),
            env={'HOME': str(Path.home()), 'PATH': '/usr/bin:/bin', 'KMC_ADOPT_FD': str(write)})
    finally:
        os.close(write)
        if child is None:
            os.close(read)
    try:
        if select.select([read], [], [], 3)[0] and os.read(read, 1) == b'1':
            return child.pid
        if child.poll() is None:
            child.terminate()
        child.wait(timeout=2)
        raise RuntimeError('No replacement heartbeat')
    finally:
        os.close(read)


def reconcile(state):
    """Called under events.lock on launch, wake and confirmed hook upgrades."""
    now = time.time()
    closed = bridge.lid_closed()
    delay = bridge.update(state, now, closed=closed)
    pid = state.get('worker')
    running = type(pid) is int and pid > 1 and bridge.live(pid)
    if running and state.get('workerVersion') != bridge.WORKER_VERSION:
        require(closed is False, 'Open the lid to transfer active tasks')
        legacy_worker(pid)
        os.kill(pid, signal.SIGTERM)
        deadline = time.monotonic() + 3
        while bridge.live(pid):
            require(time.monotonic() < deadline, 'Previous worker still running')
            time.sleep(.05)
        running = False
    if not running:
        state.pop('worker', None)
        state.pop('workerVersion', None)
        if delay:
            try:
                state['worker'] = start_checked()
                state['workerVersion'] = bridge.WORKER_VERSION
            except Exception:
                # The transaction will roll back settings and leave state.json
                # untouched. Resume supervision from that saved state.
                bridge.ensure_worker()
                raise
    return delay, closed


def resume_tracking():
    with bridge.locked(read_only=True) as state:
        if not (state.get('active') or state.get('worker') or state.get('manualUntil') or state.get('unplugUntil')
                or state.get('until')):
            return
        delay, closed = reconcile(state)
        bridge.save_state(state)
        bridge.schedule(state, delay)
        bridge.signal_lease(state, delay, closed)
        bridge.save_state(state)


def change_tools(action):
    """Serialize hook edits with the worker and with in-flight tool callbacks."""
    cleanup = action == 'cleanup'
    install = action.startswith('connect-')
    tools = tuple(provider_config.PATHS) if cleanup else (action.partition('-')[2],)
    require(all(tool in provider_config.PATHS for tool in tools), 'Unknown provider')
    sync = cleanup
    with bridge.locked(read_only=True) as state, provider_config.transaction() as edits:
        if cleanup:
            # A task may have started since the menu's confirmation dialog.
            now = time.time()
            require(state.get('until', 0) <= now and state.get('unplugUntil', 0) <= now,
                    'Finish tasks and timers before removing')
            bridge.update(state, now)
            manual = state.get('manualUntil', 0)
            require(not state.get('active') and manual != -1 and manual <= now
                    and state.get('until', 0) <= now, 'Finish tasks and timers before removing')
        disabled = set(state.get('disabledProviders', []))
        for tool in tools:
            status = provider_config.configure(Path.home(), tool, 'status')
            upgrade = install and status == 'upgrade'
            previous_edits = len(edits)
            result = provider_config.configure(Path.home(), tool, 'install' if install else 'uninstall',
                                               edits=edits)
            require(result == ('ready' if install else 'missing'), 'Check tool settings: ' + tool)
            if tool == 'codex':
                state.pop('codexHookChecks', None)
                state['codexHistoryEnabled'] = install
                if install:
                    state.update(codexHistory='checking', codexHistoryAt=time.time(), codexTrust='unknown')
                else:
                    for field in ('codexHistory', 'codexHistoryAt', 'codexTrust', 'codexFinished'):
                        state.pop(field, None)
            # A repaired registration needs a fresh start/end pair. Reusing
            # unchanged hooks on update must keep the previous verification.
            repaired = install and tool in ('claude', 'antigravity') and len(edits) > previous_edits
            if not install or upgrade or repaired:
                state.get('checks', {}).pop(tool, None)
                for job in state.get('active', {}).values():
                    if job.get('provider', 'codex') == tool:
                        job.pop('observedStart', None)
            if install:
                disabled.discard(tool)
            else:
                disabled.add(tool)
        state['disabledProviders'] = sorted(disabled)
        if cleanup:
            # Ignore late events from tools that cached their hook definitions.
            state.update(active={}, until=0, manualUntil=0, paused=False)
        elif upgrade:
            reconcile(state)
            sync = True
        elif not install:
            # Keep other tools and any explicit manual deadline. A deliberate
            # disconnect isn't an end-of-turn event that starts a new grace timer.
            active = state.get('active', {})
            for chat, job in list(active.items()):
                if job.get('provider', 'codex') in tools:
                    del active[chat]
                    sync = True
        bridge.save_state(state)
    if sync:
        # Re-read under the event lock, so a newly arrived job cannot be released.
        # An absent service must not prevent removal of the user's hooks.
        bridge.control('sync-lid')


def check_codex_approval():
    """Refresh only the approval snapshot, outside the task recovery path."""
    import codex_trust

    def generation(state):
        stamp = state.get('codexHistoryAt')
        require(state.get('codexHistoryEnabled') is True
                and 'codex' not in state.get('disabledProviders', [])
                and state.get('codexHistory') in ('ok', 'partial', 'unavailable')
                and type(stamp) in (int, float) and stamp > 0, 'Codex is not ready')
        return stamp, state.get('codexHistory'), state.get('codexTrust'), state.get('codexHookChecks')

    home = Path.home()
    with bridge.locked(read_only=True) as state:
        before = generation(state)
    # Never hold events.lock over the external verifier.
    snapshot = codex_trust.approval_files(home)
    trust, checks = codex_trust.inspect_hooks(home, snapshot=snapshot)
    only_ours = codex_trust.exclusive(home, snapshot, checks)
    with bridge.locked(read_only=True) as state:
        require(generation(state) == before and codex_trust.approval_files(home) == snapshot,
                'Codex settings changed')
        state.update(codexTrust=trust, codexHookChecks=checks)
        bridge.save_state(state)
    return 'exclusive' if only_ours else 'individual'


def run(action):
    require(os.getuid() != 0 and os.getuid() == os.geteuid(), 'Run as the login user')
    if action in ('ac-on', 'ac-off', 'preflight', 'upgrade', 'setup', 'activate', 'rollback'):
        check_hook()
    if action == 'status':
        print('hook: bundled')
        print('service:', bridge.service_status())
        if HELPER.exists():
            check_service()
            print('machine:',machine())
    elif action in ('ac-on', 'ac-off'):
        legacy_ac(action == 'ac-on')
    elif action == 'preflight':
        preflight()
    elif action == 'upgrade':
        upgrade()
    elif action in ('setup', 'activate'):
        require(TARGET.read_bytes() == OLD.read_bytes(), 'Other hook already installed')
        if action == 'setup':
            preflight()
        check_service()
        try:
            swap(OLD, NEW)
        except Exception:
            if TARGET.read_bytes()==NEW.read_bytes() and Path('/Applications/Amphetamine.app').exists():
                swap(NEW, OLD)
            if TARGET.read_bytes()==OLD.read_bytes():
                bridge.send(False)
            raise
        print('Power integration ready. Existing app retained until verification.')
    elif action == 'reconcile':
        resume_tracking()
    elif action == 'check-codex-approval':
        print(check_codex_approval())
    elif action == 'recover-codex':
        import codex_history
        codex_history.recover()
    elif action == 'cleanup' or action.startswith(('connect-', 'disconnect-')):
        change_tools(action)
    elif (action.startswith(('finish-', 'manual-', 'enable-', 'disable-', 'grace-', 'unplug-'))
          or action in ('pause', 'resume', 'restore-manual', 'sync-lid')):
        if action == 'resume' or (action.startswith(('manual-', 'unplug-'))
                                  and action not in ('manual-stop', 'unplug-stop')):
            check_service(manual_timer=action.startswith('manual-'))
        subprocess.run([PY, '-IB', str(NEW), action], check=True, timeout=8)
    elif action == 'rollback':
        require(Path('/Applications/Amphetamine.app').exists(), 'Restore Amphetamine.app first')
        require(machine()['lid']=='0', 'Open the lid before rollback')
        swap(NEW, OLD)
        bridge.send(False)
    else:
        raise RuntimeError('Unknown power command')


if __name__=='__main__':
    os.umask(0o077)
    action = sys.argv[1] if len(sys.argv) == 2 else 'status'
    if action == 'check-codex-approval':
        try:
            run(action)
        except Exception:
            # Malformed input or an I/O exception can include paths and user data.
            sys.exit(1)
    else:
        run(action)
