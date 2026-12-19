"""Audit and edit only the user-level coding hooks owned by KEEP MOVING AND CODE ON."""
import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import stat
import sys

try:
    import tomllib
except ImportError:  # Apple's development Python 3.9
    tomllib = None

NAME = 'keep-moving-and-code-on'
SCRIPT = Path(__file__).resolve().with_name('codex_awake.py')
LEGACY = Path('.codex/hooks/codex_awake.py')
BUILD_17_SHA = 'b3c7f47d9b86e96a049de17522b7df3ec4f9f77048ac5312f0f9996420011614'
BUILD_18_SHA = '9e7ae24cb3bca1b4d2c115186842225373227d1c93116497ee37776f8d7eb699'
# https://developers.openai.com/codex/hooks/
# https://code.claude.com/docs/en/hooks
# https://antigravity.google/docs/hooks/ (App, CLI and IDE share this file)
# https://geminicli.com/docs/hooks/reference/
PATHS = {
    'codex': Path('.codex/hooks.json'),
    'claude': Path('.claude/settings.json'),
    'antigravity': Path('.gemini/config/hooks.json'),
    'gemini': Path('.gemini/settings.json'),
}
EVENTS = {
    'codex': ('UserPromptSubmit', 'Stop', 'Interrupt', 'SessionEnd', 'PreToolUse', 'PostToolUse'),
    'claude': ('UserPromptSubmit', 'Stop', 'StopFailure', 'SessionEnd', 'PreToolUse', 'PostToolUse'),
    'antigravity': ('PreInvocation', 'Stop'),
    'gemini': ('BeforeAgent', 'AfterAgent', 'SessionEnd'),
}


def version_number(value):
    if not re.fullmatch(r'[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}', value):
        raise argparse.ArgumentTypeError('expected a verified release number, e.g. 2.1.335')
    return tuple(map(int, value.split('.')))


def hook_group(home, provider, legacy=False):
    # Only recognize our exact pre-3.0 commands. New registrations always use
    # the same isolated interpreter and bundled bridge as the menu application.
    args = ['/usr/bin/python3', '-I', str(home / LEGACY)] if legacy else [
        sys.executable, '-IB', str(SCRIPT)]
    if provider == 'codex':
        return {'hooks': [{'type': 'command', 'command': 'exec ' + shlex.join(args), 'timeout': 3}]}
    command = shlex.join(args + ['provider-' + provider])
    handler = {'type': 'command', 'command': command, 'timeout': 5}
    if provider == 'gemini':
        handler.update(name=NAME, timeout=5000)  # milliseconds
    if provider == 'antigravity':
        return handler
    return {'hooks': [handler]}


def require(condition):
    if not condition:
        raise ValueError('conflicting settings')


def unique_object(items):
    obj = dict(items)
    require(len(obj) == len(items))
    return obj


def is_disabled(provider, config, section, command):
    if provider == 'codex':
        return False  # Codex uses config.toml, checked separately.
    if provider == 'claude':
        return config.get('disableAllHooks') is True
    if provider == 'antigravity':
        return section.get('enabled') is False
    flags = config.get('hooksConfig', {})
    require(isinstance(flags, dict))
    disabled = flags.get('disabled', [])
    require(isinstance(disabled, list))
    return flags.get('enabled') is False or NAME in disabled or command in disabled


def codex_inline_hooks(data):
    # Approval keys can contain command-like text but are never hook definitions.
    section = data.get('hooks', {})
    require(isinstance(section, dict))
    return {key: value for key, value in section.items() if key != 'state'}


def check_codex_settings(raw):
    """Never edit preferences or grant hook trust on the user's behalf."""
    text = (raw or b'').decode()
    if tomllib:
        data = tomllib.loads(text)
        flags = data.get('features', {})
        require(isinstance(flags, dict))
        require('codex_awake.py' not in str(codex_inline_hooks(data)))
        return flags.get('hooks', flags.get('codex_hooks')) is not False
    # Source builds using Apple's Python have no TOML parser. Fail closed
    # on a possible duplicate or an explicit opt-out.
    require('codex_awake.py' not in text)
    return not re.search(r'(?m)^\s*(?:features\.)?(?:codex_)?hooks\s*=\s*false\b', text)


def known_legacy_script(home):
    with directory(home, LEGACY.parent) as fd:
        content = read_file(fd, LEGACY.name)
        return content is not None and (
            hashlib.sha256(content).hexdigest() in (BUILD_17_SHA, BUILD_18_SHA) or content == SCRIPT.read_bytes())


def edit(config, home, provider, action, version):
    """Return new status and whether the caller should commit the edit."""
    section_key = NAME if provider == 'antigravity' else 'hooks'
    section = config.get(section_key, {})
    require(isinstance(section, dict))
    group = hook_group(home, provider)
    legacy = hook_group(home, provider, legacy=True)
    if action != 'uninstall':
        for owned in (group, legacy):
            command = (owned if provider == 'antigravity' else owned['hooks'][0])['command']
            if is_disabled(provider, config, section, command):
                return 'disabled', False

    required = EVENTS[provider]
    events = required
    if provider == 'claude':
        events += ('Interrupt',)
        # Older releases reject unknown event keys. Never run a binary from PATH
        # to infer its version. A caller can pass an independently verified version.
        if version and version >= (2, 1, 335):
            required = events

    present = {}
    legacy_checked = False
    for event in events:
        groups = section.get(event, [])
        require(isinstance(groups, list))
        for entry in groups:
            require(isinstance(entry, dict))
            if entry == group or entry == legacy:
                if entry == legacy and not legacy_checked:
                    try:
                        require(known_legacy_script(home))
                    except FileNotFoundError:
                        require(False)
                    legacy_checked = True
                require(event not in present)
                present[event] = entry
                continue
            # A modified hook or matcher must not result in a second registration.
            handlers = entry.get('hooks', [entry])
            require(isinstance(handlers, list))
            for handler in handlers:
                require(isinstance(handler, dict))
                cmd = handler.get('command', '')
                require(not (isinstance(cmd, str) and 'codex_awake.py' in cmd))
                require(provider != 'gemini' or handler.get('name') != NAME)
    if provider == 'antigravity' and section_key in config and not present and action != 'uninstall':
        # Another hook already owns our name.
        return 'conflict', False

    missing = set(required) - present.keys()
    old = [name for name, entry in present.items() if entry == legacy]
    if action == 'status':
        if old or (missing and missing <= {'PreToolUse', 'PostToolUse'}):
            return 'upgrade', False
        if not missing:
            return 'ready', False
        return ('partial' if present else 'missing'), False
    if action == 'install':
        for event in old:
            entries = section[event]
            entries[entries.index(legacy)] = group
        for event in required:
            if event in missing:
                section.setdefault(event, []).append(group)
        config[section_key] = section
        return 'ready', bool(missing or old)

    require(action == 'uninstall')
    for event, owned in present.items():
        section[event].remove(owned)
        if not section[event]:
            del section[event]
    if present and not section:
        del config[section_key]
    return 'missing', bool(present)


@contextmanager
def directory(home, relative, create=False):
    """Hold the directory open across the edit and never follow a settings symlink."""
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open(home, flags)
    try:
        for part in relative.parts:
            if create:
                try:
                    os.mkdir(part, 0o700, dir_fd=fd)
                except FileExistsError:
                    pass
            child = os.open(part, flags, dir_fd=fd)
            os.close(fd)
            fd = child
            require(os.fstat(fd).st_uid == os.getuid())
        yield fd
    finally:
        os.close(fd)


def read_file(fd, name):
    try:
        file_fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    except FileNotFoundError:
        return None
    with os.fdopen(file_fd, 'rb') as stream:
        info = os.fstat(file_fd)
        require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and info.st_nlink == 1)
        return stream.read()


def write_new(fd, name, data):
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
    file_fd = os.open(name, flags, 0o600, dir_fd=fd)
    try:
        with os.fdopen(file_fd, 'wb') as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
    except OSError:
        os.unlink(name, dir_fd=fd)
        raise


def save(fd, name, original, config):
    data = (json.dumps(config, ensure_ascii=False, allow_nan=False, indent=2) + '\n').encode()
    prefix = f'.{name}.{NAME}.{secrets.token_hex(8)}'
    temp = prefix + '.tmp'
    write_new(fd, temp, data)
    try:
        if original is None:
            # Exclusive creation even if the provider created its file meanwhile.
            os.link(temp, name, src_dir_fd=fd, dst_dir_fd=fd)
        else:
            require(os.stat(name, dir_fd=fd, follow_symlinks=False).st_mode & stat.S_IWUSR)
            write_new(fd, prefix + '.bak', original)
            require(read_file(fd, name) == original)
            os.replace(temp, name, src_dir_fd=fd, dst_dir_fd=fd)
        return data
    finally:
        try:
            os.unlink(temp, dir_fd=fd)
        except FileNotFoundError:
            pass


@contextmanager
def transaction():
    """Undo our own completed edits if another provider or state commit fails."""
    edits = []
    try:
        yield edits
    except Exception:
        failures = []
        for home, path, before, written in reversed(edits):
            try:
                with directory(home, path.parent) as fd:
                    require(read_file(fd, path.name) == written)
                    if before is None:
                        os.unlink(path.name, dir_fd=fd)
                    else:
                        temp = f'.{path.name}.{NAME}.{secrets.token_hex(8)}.tmp'
                        write_new(fd, temp, before)
                        try:
                            require(read_file(fd, path.name) == written)
                            os.replace(temp, path.name, src_dir_fd=fd, dst_dir_fd=fd)
                        finally:
                            try:
                                os.unlink(temp, dir_fd=fd)
                            except FileNotFoundError:
                                pass
            except (OSError, ValueError):
                failures.append(path.name)
        if failures:
            raise RuntimeError('Settings changed during rollback. Check the backups.')
        raise


def configure(home, provider, action, version=None, edits=None):
    path = PATHS[provider]
    try:
        if action != 'uninstall' and (not SCRIPT.is_file() or SCRIPT.is_symlink()):
            return 'error'
        with directory(home, path.parent, create=action == 'install') as fd:
            if (provider == 'codex' and action != 'uninstall'
                    and not check_codex_settings(read_file(fd, 'config.toml'))):
                return 'disabled'
            raw = read_file(fd, path.name)
            config = {} if raw is None else json.loads(raw.decode(), object_pairs_hook=unique_object)
            require(isinstance(config, dict))
            status, changed = edit(config, home, provider, action, version)
            if changed:
                written = save(fd, path.name, raw, config)
                if edits is not None:
                    edits.append((home, path, raw, written))
            return status
    except FileNotFoundError:
        return 'error' if action == 'install' else 'missing'
    except (ValueError, RecursionError):
        return 'conflict'
    except OSError:
        return 'error'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('status', 'install', 'uninstall'))
    parser.add_argument('--only', nargs='+', choices=PATHS)
    parser.add_argument('--claude-version', type=version_number)
    args = parser.parse_args()
    if args.action != 'status' and not args.only:
        parser.error('select each tool to change with --only')
    target = {'install': 'ready', 'uninstall': 'missing'}.get(args.action)
    tools = dict.fromkeys(args.only or PATHS)
    try:
        with transaction() as edits:
            result = {p: configure(Path.home(), p, args.action, args.claude_version, edits)
                      for p in tools}
            if target and any(value != target for value in result.values()):
                raise ValueError('Tool settings not applied')
    except ValueError:
        for p in tools:
            if result[p] == target:
                result[p] = configure(Path.home(), p, 'status', args.claude_version)
        print(json.dumps(result, sort_keys=True))
        return 1
    print(json.dumps(result, sort_keys=True))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
