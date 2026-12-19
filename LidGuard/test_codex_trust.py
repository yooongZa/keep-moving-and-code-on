"""No app-server is launched. All credentials and approval records are synthetic."""
from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import codex_trust as t
import codex_awake as guard
import codex_history as history
import switch_bridge as switch


class HookTrust(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.path = self.home / '.codex/hooks.json'
        self.path.parent.mkdir()
        self.config = self.path.with_name('config.toml')
        self.group = t.config.hook_group(self.home, 'codex')
        self.hooks = {e: [{'hooks': [{'type': 'command', 'command': 'other'}]}, self.group]
                      for e in t._EVENTS}
        self.path.write_text(json.dumps({'hooks': self.hooks}))
        self.hashes = {e: 'sha256:' + str(i) * 64 for i, e in enumerate(t._EVENTS)}
        probe = patch.object(t, '_probe', return_value=self.hashes)
        self.probe = probe.start()
        self.addCleanup(probe.stop)

    def write_records(self, records, index=1):
        self.config.write_text(''.join(
            f'[hooks.state."{t._key(self.path, name, index)}"]\ntrusted_hash = "{value}"\n'
            for name, value in records.items()))

    def prepare_refresh(self):
        self.own = {e: [self.group] for e in t._EVENTS}
        self.path.write_text(json.dumps({'hooks': self.own}))
        self.root = self.home / 'support'
        for change in (patch.object(Path, 'home', return_value=self.home),
                       patch.object(guard, 'ROOT', self.root),
                       patch.dict(os.environ, CODEX_HOME=str(self.path.parent))):
            change.start()
            self.addCleanup(change.stop)
        self.initial = dict(codexHistoryEnabled=True, codexHistory='ok', codexHistoryAt=12,
                            codexTrust='unknown', active={'existing': {'expires': 123}},
                            manualUntil=456, checks={'codex': 'verified'}, paused=True)
        with guard.locked() as state:
            state.update(self.initial)

    def refresh(self):
        output = io.StringIO()
        with redirect_stdout(output):
            switch.run('check-codex-approval')
        return output.getvalue()

    @unittest.skipUnless(t.config.tomllib, 'requires TOML support')
    def test_refresh_is_approval_only_and_never_persists_scope(self):
        self.prepare_refresh()
        self.config.write_text('[features]\nhooks = true\n[hooks.state."foreign/codex_awake.py:hooks:1:0"]\n'
                               'trusted_hash = "stale"\n')
        before = self.path.read_bytes(), self.config.read_bytes()
        with patch.object(history.SessionIndex, 'scan') as scan, patch.object(guard, 'update') as update, \
                patch.object(guard, 'send') as send, patch.object(t.config, 'save') as save:
            self.assertEqual(self.refresh(), 'exclusive\n')
            for mock in (scan, update, send, save, self.probe):
                mock.assert_not_called()
        self.assertEqual(before, (self.path.read_bytes(), self.config.read_bytes()))
        with guard.locked(read_only=True) as state:
            self.assertEqual(state, dict(self.initial, codexTrust='review',
                                         codexHookChecks=dict.fromkeys(t._EVENTS, 'review')))
        self.write_records(self.hashes, index=0)
        self.assertEqual(self.refresh(), 'exclusive\n')
        self.probe.assert_called_once_with(self.group)
        self.probe.side_effect = ValueError()
        self.assertEqual(self.refresh(), 'individual\n')

    @unittest.skipUnless(t.config.tomllib, 'requires TOML support')
    def test_extra_or_uncertain_sources_always_use_individual_review(self):
        self.prepare_refresh()
        for extra in ('[hooks]\nStop = []', '[profiles.test.hooks]\nStop = []',
                      '[hooks]\nUserPromptSubmit = [{command="other"}]',
                      'hooks_file = "other"', 'include = ["other"]'):
            with self.subTest(extra=extra):
                self.config.write_text(extra)
                self.assertEqual(self.refresh(), 'individual\n')
        self.config.unlink()
        with patch.dict(os.environ, CODEX_HOME='/other'):
            self.assertEqual(self.refresh(), 'individual\n')
        for value in ({'hooks': self.hooks}, {'hooks': self.own, 'unknown': 1},
                      {'hooks': dict(self.own, AnotherEvent=[])},
                      {'hooks': dict(self.own, Stop=[self.group, {'hooks': []}])}):
            self.path.write_text(json.dumps(value))
            self.assertEqual(self.refresh(), 'individual\n')
        self.group['hooks'][0]['timeout'] = 3.0
        self.path.write_text(json.dumps({'hooks': self.own}))
        self.assertEqual(self.refresh(), 'individual\n')

    def test_reject_disabled_registration_without_touching_tasks(self):
        self.prepare_refresh()
        self.config.write_text('[features]\nhooks = false\n')
        with self.assertRaises(ValueError):
            self.refresh()
        with guard.locked(read_only=True) as state:
            self.assertEqual(state, self.initial)

    @unittest.skipUnless(t.config.tomllib, 'requires TOML support')
    def test_recovery_probe_cannot_overwrite_a_newer_approval_only_refresh(self):
        self.prepare_refresh()
        with guard.locked() as state:
            state['active'] = {}
        inspect = t.inspect_hooks
        def overlap(home, *, snapshot=None):
            if snapshot is not None:
                return inspect(home, snapshot=snapshot)
            self.assertEqual(self.refresh(), 'exclusive\n')
            return t.uniform('trusted')
        with patch.object(t, 'inspect_hooks', side_effect=overlap), \
                patch.object(history.SessionIndex, 'scan', return_value=('ok', {})):
            history.recover()
        with guard.locked(read_only=True) as state:
            self.assertEqual(state['codexTrust'], 'review')
            self.assertEqual(state['codexHookChecks'], dict.fromkeys(t._EVENTS, 'review'))

    def test_approval_refresh_rejects_missing_and_pending_state(self):
        self.prepare_refresh()
        for invalid in ({}, dict(self.initial, codexHistory='checking'),
                        dict(self.initial, codexHistoryEnabled=False),
                        dict(self.initial, disabledProviders=['codex'])):
            with guard.locked() as state:
                state.clear()
                state.update(invalid)
            with self.assertRaises(RuntimeError):
                self.refresh()
            with guard.locked(read_only=True) as state:
                self.assertEqual(state, invalid)
        self.probe.assert_not_called()

    @unittest.skipUnless(t.config.tomllib, 'requires TOML support')
    def test_approval_refresh_rejects_registration_and_generation_races(self):
        self.prepare_refresh()
        self.write_records(self.hashes, index=0)
        def change_generation(group):
            with guard.locked() as state:
                state['codexHistoryAt'] += 1
            return self.hashes
        def change_files(group):
            self.config.write_text('')
            return self.hashes
        for change in (change_generation, change_files):
            self.probe.side_effect = change
            with self.assertRaises(RuntimeError):
                self.refresh()
            with guard.locked(read_only=True) as state:
                self.assertNotIn('codexHookChecks', state)
                self.assertEqual(state['codexTrust'], 'unknown')
        self.path.write_text('{}')
        with self.assertRaises(ValueError):
            self.refresh()

    @unittest.skipUnless(t.config.tomllib, 'requires TOML support')
    def test_partial_approvals_check_exact_handlers_once(self):
        self.assertEqual(t.inspect_hooks(self.home), t.uniform('review'))
        self.probe.assert_not_called()
        names = list(self.hashes)
        for count in range(1, 7):
            approved = {name: self.hashes[name] for name in names[:count]}
            approved['UserPromptSubmit'] = 'sha256:' + 'a' * 64
            self.write_records(approved)
            before = self.config.read_bytes(), self.path.read_bytes()
            expected = dict.fromkeys(names, 'review')
            expected.update(dict.fromkeys(names[1:count], 'trusted'))
            self.assertEqual(t.inspect_hooks(self.home), ('review', expected))
            self.probe.assert_called_once_with(self.group)
            self.probe.reset_mock()
            self.assertEqual(before, (self.config.read_bytes(), self.path.read_bytes()))
        self.write_records(self.hashes)
        self.assertEqual(t.inspect_hooks(self.home), t.uniform('trusted'))

    @unittest.skipUnless(t.config.tomllib, 'requires TOML support')
    def test_partial_failure_and_disabled_priority(self):
        self.write_records({'Stop': self.hashes['Stop']})
        self.probe.side_effect = ValueError()
        expected = dict.fromkeys(t._EVENTS, 'review')
        expected['Stop'] = 'unknown'
        self.assertEqual(t.inspect_hooks(self.home), ('review', expected))
        self.probe.assert_called_once_with(self.group)
        self.probe.reset_mock()
        with self.config.open('a') as f:
            f.write('enabled = false\n')
        expected['Stop'] = 'disabled'
        self.assertEqual(t.inspect_hooks(self.home), ('disabled', expected))
        self.probe.assert_not_called()
        self.config.write_text('[features]\nhooks = false\n')
        self.assertEqual(t.inspect_hooks(self.home), t.uniform('disabled'))

    @unittest.skipUnless(t.config.tomllib, 'requires TOML support')
    def test_invalid_enable_flags_never_show_stored_approvals_as_trusted(self):
        self.write_records(self.hashes)
        entries = self.config.read_text()
        for extra in ('[features]\nhooks = "false"', '[features]\ncodex_hooks = 0',
                      'enabled = "false"', 'enabled = 1'):
            with self.subTest(extra=extra):
                self.config.write_text(entries + extra + '\n')
                self.assertEqual(t.inspect_hooks(self.home), t.uniform('unknown'))
        self.probe.assert_not_called()

    @unittest.skipUnless(t.config.tomllib, 'requires TOML support')
    def test_partial_results_dropped_on_concurrent_change(self):
        self.write_records({'Stop': self.hashes['Stop']})
        def changed(group):
            self.path.write_text('{}')
            return self.hashes
        self.probe.side_effect = changed
        self.assertEqual(t.inspect_hooks(self.home), t.uniform('unknown'))

    @unittest.skipUnless(t.config.tomllib, 'requires TOML support')
    def test_missing_moved_changed_and_complete(self):
        self.assertEqual(t.status(self.home), 'review')
        self.probe.assert_not_called()
        self.write_records(dict(list(self.hashes.items())[:-1]))
        self.assertEqual(t.status(self.home), 'review')
        self.probe.assert_called_once_with(self.group)
        self.probe.reset_mock()
        self.write_records(self.hashes, index=0)
        self.assertEqual(t.status(self.home), 'review')
        self.probe.assert_not_called()
        self.write_records(dict(self.hashes, Stop='sha256:' + 'a' * 64))
        self.assertEqual(t.status(self.home), 'review')
        self.write_records(self.hashes)
        before = self.config.read_bytes(), self.path.read_bytes()
        self.assertEqual(t.status(self.home), 'trusted')
        self.probe.assert_called_with(self.group)
        self.assertEqual(before, (self.config.read_bytes(), self.path.read_bytes()))
        self.assertEqual(set(self.path.parent.iterdir()), {self.path, self.config})

    @unittest.skipUnless(t.config.tomllib, 'requires TOML support')
    def test_disabled_broken_missing_and_duplicate(self):
        self.config.write_text('[features]\nhooks = false\n')
        self.assertEqual(t.status(self.home), 'disabled')
        self.config.write_text('bad syntax')
        self.assertEqual(t.status(self.home), 'unknown')
        self.write_records(self.hashes)
        for stop in ([], [self.group, self.group], [dict(self.group, matcher='only')]):
            self.hooks['Stop'] = stop
            self.path.write_text(json.dumps({'hooks': self.hooks}))
            self.assertEqual(t.status(self.home), 'unknown')
        self.probe.assert_not_called()

    @unittest.skipUnless(t.config.tomllib, 'requires TOML support')
    def test_timeout_settings_change_and_missing_cli(self):
        self.write_records(self.hashes)
        for error in [ValueError(), OSError(), subprocess.TimeoutExpired('app-server', 1)]:
            self.probe.side_effect = error
            self.assertEqual(t.status(self.home), 'unknown')

        def changed(group):
            self.config.write_text('')
            return self.hashes

        self.probe.side_effect = changed
        self.assertEqual(t.status(self.home), 'unknown')

    def test_no_toml_parser(self):
        with patch.object(t.config, 'tomllib', None):
            self.assertEqual(t.status(self.home), 'unknown')
        self.probe.assert_not_called()

    def test_reject_mismatched_official_metadata(self):
        handler = self.group['hooks'][0]
        items = [dict(eventName=e[0].lower() + e[1:], source='user', sourcePath=str(self.path),
                      command=handler['command'], handlerType='command', timeoutSec=3, matcher=None,
                      enabled=True, trustStatus='untrusted', currentHash=self.hashes[e],
                      key=t._key(self.path, e, 0), **{'async': False}) for e in t._EVENTS]
        entry = dict(cwd='/', errors=[], warnings=[], hooks=items)
        response = {'data': [entry]}
        self.assertEqual(t._hashes(response, self.path, handler), self.hashes)
        for key, value in [('source', 'project'), ('sourcePath', '/other'), ('enabled', False),
                           ('command', 'other'), ('trustStatus', 'trusted'), ('async', True),
                           ('key', 'unexpected'), ('eventName', items[1]['eventName']),
                           ('currentHash', 'bad')]:
            entry['hooks'] = [dict(items[0], **{key: value})] + items[1:]
            with self.assertRaises(ValueError):
                t._hashes(response, self.path, handler)
        entry['hooks'] = items[:-1]
        with self.assertRaises(ValueError):
            t._hashes(response, self.path, handler)


if __name__ == '__main__':
    unittest.main()
