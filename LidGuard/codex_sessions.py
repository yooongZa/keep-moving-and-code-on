"""Read one bounded snapshot of local Codex lifecycle events for recovery."""
from contextlib import contextmanager
from datetime import datetime
import json
import os
from pathlib import Path
import re
import stat


_WINDOW = 2 * 3600
_BUDGET = 512 * 1024 * 1024
_LINE = 4 * 1024 * 1024
_DIR = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
_ID = re.compile(r'[a-zA-Z0-9_-]{1,128}')
_PROGRESS = {'item_completed', 'exec_command_end', 'patch_apply_end', 'mcp_tool_call_end'}
_ITEMS = {'CommandExecution', 'McpToolCall', 'FileChange', 'AgentMessage', 'Reasoning',
          'WebSearch', 'ImageView', 'ImageGeneration', 'DynamicToolCall', 'ContextCompaction'}
_RESPONSE = re.compile(rb'^\{\s*"timestamp"\s*:\s*"[^"]+"\s*,\s*(?:"ordinal"\s*:\s*\d+\s*,\s*)?'
                       rb'"type"\s*:\s*"response_item"\s*,')
_END = {'task_complete', 'turn_aborted'}


@contextmanager
def _directory(parent, name):
    fd = os.open(name, _DIR, dir_fd=parent)
    try:
        yield fd
    finally:
        os.close(fd)


def _days(root, depth=0, parts=()):
    for name in os.listdir(root):
        if len(name) != (4 if depth == 0 else 2) or not name.isdecimal():
            continue
        if depth == 2:
            yield parts + (name,)
        else:
            with _directory(root, name) as child:
                yield from _days(child, depth + 1, parts + (name,))


@contextmanager
def _day(root, parts):
    year, month, day = parts
    with _directory(root, year) as y, _directory(y, month) as m, _directory(m, day) as d:
        yield d


def _identifier(value):
    if not isinstance(value, str) or not _ID.fullmatch(value):
        raise ValueError
    return value


def _session(meta, name):
    source = meta.get('source')
    if isinstance(source, dict) and 'subagent' in source:
        return None
    if source == 'vscode':
        if meta.get('originator') != 'Codex Desktop':
            return None
    elif source == 'cli':
        if meta.get('originator') not in ('codex_cli_rs', 'codex-tui', 'codex_cli', 'Codex CLI'):
            return None
    else:
        if not isinstance(source, str):
            raise ValueError
        return None
    sid = _identifier(meta.get('id'))
    if meta.get('session_id', sid) != sid or not name.endswith('-' + sid + '.jsonl'):
        raise ValueError
    return sid


def _time(value, now):
    if not isinstance(value, str):
        raise ValueError
    if value.endswith('Z'):
        value = value[:-1] + '+00:00'
    date = datetime.fromisoformat(value)
    if date.tzinfo is None or date.timestamp() > now + 5:
        raise ValueError
    return min(date.timestamp(), now)


class _Session:
    def __init__(self):
        self.session = None
        self.event = None
        self.ignored = False

    def accept(self, line, name, now):
        # No need to decode the model's response bodies or tool results.
        if self.session and _RESPONSE.match(line, 0, 160):
            return
        row = json.loads(line)
        if not isinstance(row, dict) or not isinstance(row.get('type'), str):
            raise ValueError
        kind, payload = row['type'], row.get('payload')
        if self.session is None:
            if kind != 'session_meta' or not isinstance(payload, dict):
                raise ValueError
            self.session = _session(payload, name)
            self.ignored = self.session is None
            return
        if kind == 'session_meta':
            if not isinstance(payload, dict) or _session(payload, name) != self.session:
                raise ValueError
            return
        if kind != 'event_msg':
            return
        if not isinstance(payload, dict) or not isinstance(payload.get('type'), str):
            raise ValueError
        action = payload['type']
        if action not in _END and action not in _PROGRESS and action != 'task_started':
            return
        if payload.get('thread_id', self.session) != self.session:
            return
        if action in _PROGRESS and not payload.get('turn_id'):
            return
        turn = _identifier(payload.get('turn_id'))
        at = _time(row.get('timestamp'), now)
        if action == 'task_started':
            if self.event is None or (turn != self.event[0] and at >= self.event[1]):
                self.event = (turn, at, at, None, False)
            return
        if not self.event or turn != self.event[0] or self.event[3] is not None:
            return
        _, start, last, _, _ = self.event
        if at < last:
            return
        if action in _END:
            self.event = (turn, start, last, at, action == 'task_complete')
        elif action != 'item_completed' or (
                isinstance(payload.get('item'), dict) and
                isinstance(payload['item'].get('type'), str) and payload['item']['type'] in _ITEMS):
            self.event = (turn, start, at, None, False)

    def read(self, day, name, info, now):
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=day)
        with os.fdopen(fd, 'rb') as stream:
            opened = os.fstat(fd)
            if (not stat.S_ISREG(opened.st_mode) or not os.path.samestat(opened, info)
                    or opened.st_nlink != 1 or opened.st_uid != os.getuid()):
                raise ValueError
            remaining = info.st_size
            while remaining and not self.ignored:
                line = stream.readline(min(_LINE, remaining))
                if not line:
                    raise ValueError
                remaining -= len(line)
                if line.endswith(b'\n'):
                    self.accept(line, name, now)
                    continue
                if not self.session or not _RESPONSE.match(line, 0, 160):
                    raise ValueError
                # Skip arbitrarily large response bodies in bounded chunks.
                while not line.endswith(b'\n'):
                    line = stream.readline(min(_LINE, remaining))
                    if not line:
                        raise ValueError
                    remaining -= len(line)
            after = os.fstat(fd)
            if after.st_size < info.st_size or (after.st_size == info.st_size and
                                                after.st_mtime_ns != info.st_mtime_ns):
                raise ValueError
            return info.st_size - remaining


class SessionIndex:
    """One directory walk per request. No recurring timer or persistent index."""
    def __init__(self, home):
        self.home = Path(home)

    def scan(self, now):
        try:
            with _directory(None, self.home) as home, _directory(home, '.codex') as codex, \
                    _directory(codex, 'sessions') as root:
                return self._scan(root, now)
        except (OSError, ValueError, OverflowError):
            return 'unavailable', {}

    def _scan(self, root, now):
        # A resumed conversation still lives in the folder where it started.
        recent, partial = [], False
        for date in _days(root):
            try:
                with _day(root, date) as day:
                    for name in os.listdir(day):
                        if not (name.startswith('rollout-') and name.endswith('.jsonl')):
                            continue
                        try:
                            info = os.stat(name, dir_fd=day, follow_symlinks=False)
                            if info.st_mtime < now - _WINDOW:
                                continue
                            if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or
                                    info.st_uid != os.getuid() or not info.st_size):
                                partial = True
                                continue
                            recent.append((date, name, info))
                        except OSError:
                            partial = True
            except OSError:
                partial = True
        events, budget = {}, _BUDGET
        for date, name, info in sorted(recent, key=lambda item: item[2].st_mtime_ns, reverse=True):
            if info.st_size > budget:
                partial = True
                continue
            session = _Session()
            try:
                with _day(root, date) as day:
                    budget -= session.read(day, name, info, now)
            except (OSError, ValueError, OverflowError, RecursionError):
                budget -= info.st_size
                partial = True
                continue
            if session.ignored:
                continue
            event = session.event
            if not event:
                partial = True
                continue
            if (event[3] or event[2]) <= now - _WINDOW:
                continue
            prior = events.get(session.session)
            if not prior or event[1] > prior[1]:
                events[session.session] = event
        return ('partial' if partial else 'ok'), events
