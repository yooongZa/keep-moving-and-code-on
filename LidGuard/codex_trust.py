"""Read-only evidence for the six user-level Codex hooks, never an approval."""
import json
import os
from pathlib import Path
import re
import select
import subprocess
import tempfile
import time

import provider_config as config


_CLI = (
    Path('/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex'),
    Path('/Applications/Codex.app/Contents/Resources/codex'),
)
_REQUIREMENT = ('=anchor apple generic and identifier "codex" and '
                'certificate leaf[subject.OU] = "2DC432GLL2" and '
                'certificate leaf[field.1.2.840.113635.100.6.1.13] exists')
_EVENTS = config.EVENTS['codex']
_HASH = re.compile(r'sha256:[0-9a-f]{64}')
_ENV = {'PATH': '/usr/bin:/bin', 'RUST_LOG': 'off'}
_ERRORS = (OSError, ValueError, KeyError, TypeError, AttributeError, RecursionError,
           RuntimeError, subprocess.SubprocessError)


def _verified_cli():
    for cli in _CLI:
        if cli.resolve() != cli or not cli.is_file():
            continue
        check = subprocess.run(
            ['/usr/bin/codesign', '--verify', '--strict', '--test-requirement', _REQUIREMENT, str(cli)],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            cwd='/', env=_ENV, timeout=1.5)
        if check.returncode == 0:
            return cli
        break
    raise ValueError


def _query(proc):
    """Bound both response size and elapsed time, ignoring unrelated notifications."""
    deadline = time.monotonic() + 1.5
    pending = b''
    remaining = 256 * 1024

    def send(request):
        proc.stdin.write(json.dumps(request).encode() + b'\n')
        proc.stdin.flush()

    def reply(number):
        nonlocal pending, remaining
        while True:
            if b'\n' not in pending:
                wait = deadline - time.monotonic()
                if remaining <= 0 or wait <= 0 or not select.select([proc.stdout], [], [], wait)[0]:
                    raise ValueError
                data = os.read(proc.stdout.fileno(), min(16384, remaining))
                if not data:
                    raise ValueError
                pending += data
                remaining -= len(data)
                continue
            line, pending = pending.split(b'\n', 1)
            msg = json.loads(line, object_pairs_hook=config.unique_object)
            if 'id' in msg:
                if msg['id'] != number or 'error' in msg:
                    raise ValueError
                return msg['result']

    send({'id': 1, 'method': 'initialize', 'params': {
        'clientInfo': {'name': 'keep-moving-and-code-on', 'version': '1'},
        'capabilities': {'experimentalApi': True}}})
    reply(1)
    send({'method': 'initialized'})
    send({'id': 2, 'method': 'hooks/list', 'params': {'cwds': ['/']}})
    return reply(2)


def _probe(group):
    # A real app-server writes installation_id, SQLite and skill files on startup.
    # Only give it the app's own handlers, without user settings, history or trust.
    cli = _verified_cli()
    with tempfile.TemporaryDirectory(dir='/private/tmp', prefix='moving-hooks-') as tmp:
        folder = Path(tmp) / '.codex'
        folder.mkdir(mode=0o700)
        (folder / 'hooks.json').write_text(json.dumps({'hooks': {e: [group] for e in _EVENTS}}))
        profile = ('(version 1)(allow default)(deny network*)(deny process-fork)'
                   '(deny process-exec)(allow process-exec (literal "' + str(cli) + '"))'
                   '(deny file-read* (subpath "/Users"))'
                   '(deny file-write*)(allow file-write* (subpath "' + tmp + '") (literal "/dev/null"))')
        env = dict(_ENV, HOME=tmp, CODEX_HOME=str(folder), TMPDIR=tmp, SQLITE_TMPDIR=tmp)
        with subprocess.Popen(['/usr/bin/sandbox-exec', '-p', profile, str(cli), 'app-server', '--stdio'],
                              cwd='/', env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, bufsize=0) as proc:
            try:
                response = _query(proc)
            finally:
                proc.stdin.close()
                try:
                    proc.wait(timeout=.2)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=.3)
        if proc.returncode:
            raise ValueError
        return _hashes(response, folder / 'hooks.json', group['hooks'][0])


def _key(path, event, index):
    snake = re.sub(r'(?<!^)(?=[A-Z])', '_', event).lower()
    return f"{path}:{snake}:{index}:0"


def _hashes(response, path, handler):
    entry, = response['data']
    if entry['cwd'] != '/' or entry['errors'] or entry['warnings']:
        raise ValueError
    expected = {name[0].lower() + name[1:]: name for name in _EVENTS}
    values = {}
    for hook in entry['hooks']:
        name = expected[hook['eventName']]
        if (name in values or hook['source'] != 'user' or hook['sourcePath'] != str(path)
                or hook['key'] != _key(path, name, 0)
                or hook['command'] != handler['command'] or hook['handlerType'] != 'command'
                or hook['timeoutSec'] != handler['timeout'] or hook['matcher'] is not None
                or hook['enabled'] is not True or hook['async'] is not False
                or hook['trustStatus'] != 'untrusted' or not _HASH.fullmatch(hook['currentHash'])):
            raise ValueError
        values[name] = hook['currentHash']
    if set(values) != set(_EVENTS):
        raise ValueError
    return values


def _read(home):
    with config.directory(home, Path('.codex')) as fd:
        return config.read_file(fd, 'hooks.json'), config.read_file(fd, 'config.toml')


def status(home):
    """Preserve the aggregate result for callers that don't need event details."""
    return inspect_hooks(home)[0]


def uniform(status):
    return status, dict.fromkeys(_EVENTS, status)


def approval_files(home):
    """Read the current registration without editing hooks or loading sessions."""
    if (not home.is_absolute() or home.resolve() != home
            or not config.SCRIPT.is_file() or config.SCRIPT.is_symlink()):
        raise ValueError
    raw, settings = _read(home)
    hooks = json.loads(raw, object_pairs_hook=config.unique_object)
    if (not config.check_codex_settings(settings)
            or config.edit(hooks, home, 'codex', 'status', None)[0] != 'ready'):
        raise ValueError
    return raw, settings


def _other_source(value):
    if isinstance(value, list):
        return any(_other_source(item) for item in value)
    if not isinstance(value, dict):
        return False
    return any('hook' in key.lower() or key in ('include', 'includes', 'config_file', 'config_path')
               or _other_source(item) for key, item in value.items())


def exclusive(home, snapshot, checks):
    """Scope is the default Codex user configuration, never project or plugin hooks."""
    if (not config.tomllib or set(checks) != set(_EVENTS)
            or any(value not in ('trusted', 'review') for value in checks.values())):
        return False
    try:
        if Path(os.environ.get('CODEX_HOME', home / '.codex')) != home / '.codex':
            return False
        raw, settings = snapshot
        actual = json.loads(raw.decode(), object_pairs_hook=config.unique_object)
        group = config.hook_group(home, 'codex')
        expected = {'hooks': {event: [group] for event in _EVENTS}}
        # Python equality alone treats 3.0 as 3 and True as 1.
        if json.dumps(actual, sort_keys=True, allow_nan=False) != json.dumps(expected, sort_keys=True):
            return False
        data = config.tomllib.loads((settings or b'').decode())
        section = data.pop('hooks', {})
        if not isinstance(section, dict) or set(section) - {'state'}:
            return False
        # State entries identify approvals, including stale ones. They cannot define hooks.
        if not isinstance(section.get('state', {}), dict):
            return False
        flags = data.get('features', {})
        for key in ('hooks', 'codex_hooks'):
            if flags.pop(key, True) is not True:
                return False
        return not _other_source(data)
    except _ERRORS:
        return False


def inspect_hooks(home, *, snapshot=None):
    """Return only fixed event names and verdicts, never approval records or commands."""
    try:
        home = Path(home)
        if not config.tomllib or not home.is_absolute() or home.resolve() != home:
            return uniform('unknown')
        raw, settings = _read(home) if snapshot is None else snapshot
        data = config.tomllib.loads((settings or b'').decode())
        flags = data.get('features', {})
        if not isinstance(flags, dict) or any(
                type(flags.get(key, True)) is not bool for key in ('hooks', 'codex_hooks')):
            return uniform('unknown')
        if flags.get('hooks', flags.get('codex_hooks', True)) is False:
            return uniform('disabled')
        hooks = json.loads(raw, object_pairs_hook=config.unique_object)
        if config.edit(hooks, home, 'codex', 'status', None)[0] != 'ready':
            return uniform('unknown')
        group = config.hook_group(home, 'codex')
        section = data.get('hooks', {})
        if 'codex_awake.py' in str(config.codex_inline_hooks(data)):
            return uniform('unknown')
        state = section.get('state', {})
        checks = dict.fromkeys(_EVENTS, 'unknown')
        approved = {}
        invalid = False
        for event in _EVENTS:
            index = hooks['hooks'][event].index(group)
            key = _key(home / config.PATHS['codex'], event, index)
            record = state.get(key, {})
            if not isinstance(record, dict) or type(record.get('enabled', True)) is not bool:
                invalid = True
            elif record.get('enabled') is False:
                checks[event] = 'disabled'
            elif 'trusted_hash' not in record:
                checks[event] = 'review'
            elif isinstance(record['trusted_hash'], str) and _HASH.fullmatch(record['trusted_hash']):
                approved[event] = record['trusted_hash']
            else:
                invalid = True
        if 'disabled' in checks.values():
            return 'disabled', checks
        if invalid:
            return 'unknown', checks
        if not approved:
            return 'review', checks

        # A single probe verifies every stored approval, including partial sets.
        # A missing approval is known even if the verifier cannot run.
        try:
            current = _probe(group)
        except _ERRORS:
            current = None
        if snapshot is None and (raw, settings) != _read(home):
            return uniform('unknown')
        if current is None:
            return ('review' if 'review' in checks.values() else 'unknown'), checks
        for event, value in approved.items():
            checks[event] = 'trusted' if current[event] == value else 'review'
        return ('review' if 'review' in checks.values() else 'trusted'), checks
    except _ERRORS:
        return uniform('unknown')
