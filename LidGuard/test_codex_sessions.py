"""Synthetic rollouts only. No Codex process, user data or network required."""
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch

import codex_sessions as cs


def row(kind, at, **payload):
    timestamp = datetime.fromtimestamp(at, timezone.utc).isoformat().replace('+00:00', 'Z')
    return json.dumps(dict(timestamp=timestamp, ordinal=3, type=kind, payload=payload),
                      separators=(',', ':')) + '\n'


def event(action, at, turn='a', **fields):
    return row('event_msg', at, type=action, turn_id=turn, **fields)


class Sessions(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.root = self.home / '.codex/sessions'
        self.index = cs.SessionIndex(self.home)
        self.now = int(time.time())
        self.start = self.now - 200

    def file(self, sid='test', days=0, source='vscode', originator='Codex Desktop'):
        d = datetime.fromtimestamp(self.now - days * 86400)
        path = self.root / d.strftime('%Y/%m/%d') / ('rollout-2026-01-01T10-00-00-' + sid + '.jsonl')
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(row('session_meta', self.start - 100, id=sid, source=source,
                            originator=originator, base_instructions='private'))
        return path

    def append(self, path, *lines):
        with path.open('a') as file:
            file.writelines(lines)

    def test_activity_and_late_completion(self):
        p = self.file()
        at = self.now - 1
        self.append(p, event('task_started', self.start - 10000, 'old'),
                    event('task_started', self.start), event('task_complete', at, 'old'),
                    event('item_completed', at, item={'type': 'CommandExecution'}, thread_id='test'),
                    event('exec_command_end', self.now, 'old'), event('token_count', self.now),
                    event('item_completed', self.now, item={'type': 'SubAgentActivity'}),
                    event('item_completed', self.now, item={'type': 'Reasoning'}, thread_id='other'),
                    row('response_item', self.now, type='message', content='private'))
        active = {'test': ('a', self.start, at, None, False)}
        self.assertEqual(self.index.scan(self.now), ('ok', active))
        self.assertNotIn('private', str(active))
        self.assertEqual(set(vars(self.index)), {'home'})
        self.append(p, event('task_complete', self.now), event('exec_command_end', self.now))
        self.assertEqual(self.index.scan(self.now), ('ok', {'test': ('a', self.start, at, self.now, True)}))

    def test_cli_desktop_and_non_primary(self):
        for sid, source, origin in [('cli', 'cli', 'codex_cli_rs'), ('desktop', 'vscode', 'Codex Desktop'),
                                    ('agent', {'subagent': {'thread_spawn': {}}}, 'Codex Desktop'),
                                    ('another', 'cli', 'another_tool'),
                                    ('ext', 'vscode', 'Other IDE'), ('exec', 'exec', 'codex_exec')]:
            self.append(self.file(sid, source=source, originator=origin), event('task_started', self.start))
        result = {sid: ('a', self.start, self.start, None, False) for sid in ('cli', 'desktop')}
        self.assertEqual(self.index.scan(self.now), ('ok', result))
        self.append(self.file('progress'), event('exec_command_end', self.now))
        self.assertEqual(self.index.scan(self.now), ('partial', result))

    def test_old_date_real_progress_and_expiry(self):
        old = self.start - 10000
        self.append(self.file('prior', 30), event('task_started', old), event('exec_command_end', self.now))
        self.append(self.file('inactive', 1), event('task_started', old), event('token_count', self.now))
        result = {'prior': ('a', old, self.now, None, False)}
        self.assertEqual(self.index.scan(self.now), ('ok', result))
        self.append(self.file('resumed', 40), event('task_started', old), event('patch_apply_end', self.now))
        result['resumed'] = result['prior']
        self.assertEqual(self.index.scan(self.now + 1), ('ok', result))
        self.assertEqual(self.index.scan(self.now + 7200), ('ok', {}))

    def test_malformed_file_does_not_hide_a_good_session(self):
        self.append(self.file(), event('task_started', self.start))
        self.append(self.file('invalid'), event('task_started', self.now + 500))
        self.append(self.file('truncated'), event('task_started', self.start),
                    event('task_complete', self.now, None))
        self.append(self.file('wrong'), row('session_meta', self.start, id='test',
                                           source='vscode', originator='Codex Desktop'))
        self.assertEqual(self.index.scan(self.now),
                         ('partial', {'test': ('a', self.start, self.start, None, False)}))

    def test_midnight_and_old_activity_timestamp(self):
        p = self.file(days=1)
        self.append(p, event('task_started', self.start), event('task_started', self.now),
                    event('item_completed', self.now, item={'type': 'StatusRefresh'}))
        expected = {'test': ('a', self.start, self.start, None, False)}
        self.assertEqual(self.index.scan(self.now), ('ok', expected))
        self.append(p, event('token_count', self.now))
        self.assertEqual(self.index.scan(self.now + 1), ('ok', expected))
        self.assertEqual(self.index.scan(self.start + 7200), ('ok', {}))

    def test_unavailable_partial_and_recovery(self):
        self.assertEqual(self.index.scan(self.now), ('unavailable', {}))
        p = self.file()
        self.append(p, event('task_started', self.start))
        self.assertEqual(self.index.scan(self.now)[0], 'ok')
        end = event('turn_aborted', self.now)
        self.append(p, end[:30])
        self.assertEqual(self.index.scan(self.now)[0], 'partial')
        self.append(p, end[30:])
        self.assertEqual(self.index.scan(self.now), ('ok', {'test': ('a', self.start, self.start, self.now, False)}))
        self.append(p, '{bad json}\n')
        self.assertEqual(self.index.scan(self.now), ('partial', {}))
        self.file()
        self.append(p, event('task_started', self.now, 'b'))
        self.assertEqual(self.index.scan(self.now)[1]['test'][0], 'b')
        new = p.with_suffix('.tmp')
        new.write_text(p.read_text().replace('"turn_id":"b"', '"turn_id":"c"'))
        new.replace(p)
        self.assertEqual(self.index.scan(self.now)[1]['test'][0], 'c')

    def test_no_external_files(self):
        p = self.file()
        self.append(p, event('task_started', self.start))
        outside = self.home / 'private'
        p.rename(outside)
        p.symlink_to(outside)
        self.assertEqual(self.index.scan(self.now), ('partial', {}))
        p.unlink()
        os.link(outside, p)
        self.assertEqual(self.index.scan(self.now), ('partial', {}))
        p.unlink()
        moved = self.home / 'other'
        p.parent.rename(moved)
        p.parent.symlink_to(moved)
        self.assertEqual(self.index.scan(self.now), ('partial', {}))

    def test_budget_long_record_and_appended_turn(self):
        p = self.file()
        self.append(p, event('task_started', self.start),
                    row('response_item', self.start, type='message', content='x' * 3000),
                    event('task_complete', self.now - 2), event('task_started', self.now, 'b'))
        with patch.object(cs, '_BUDGET', 512), patch.object(cs, '_LINE', 512):
            self.assertEqual(self.index.scan(self.now)[0], 'partial')
        with patch.object(cs, '_LINE', 512):
            status, events = self.index.scan(self.now)
            self.assertEqual((status, events), ('ok', {'test': ('b', self.now, self.now, None, False)}))


if __name__ == '__main__':
    unittest.main()
