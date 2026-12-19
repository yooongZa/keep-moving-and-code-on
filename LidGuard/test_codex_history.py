"""Exercise consent, recovery and power requests with temporary state and a fake service."""
from datetime import datetime, timezone
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import codex_awake as guard
import codex_history as history
import provider_config as providers
import switch_bridge as switch


def open_turn(turn='A', start=100, last=110):
    return (turn, start, last, None, False)


def end_turn(turn='A', at=120, completed=True):
    return (turn, 100, 110, at, completed)


class History(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.root = self.home / 'support'
        for change in (patch.object(Path, 'home', return_value=self.home),
                       patch.object(guard, 'ROOT', self.root),
                       patch.object(guard, 'lid_closed', return_value=True),
                       patch.object(guard, 'ensure_worker'),
                       patch.object(history.codex_trust, 'inspect_hooks',
                                    return_value=history.codex_trust.uniform('review')),
                       patch.object(guard, 'send', return_value=True)):
            change.start()
            self.addCleanup(change.stop)
        self.state = {'codexHistoryEnabled': True}
        self.hooks = self.home / providers.PATHS['codex']

    def hook(self, action, now, turn='A'):
        guard.update(self.state, now, {'session_id': 's', 'turn_id': turn,
                     'hook_event_name': action}, closed=True)

    def scan(self, events, now=115, status='ok'):
        history.apply(self.state, (status, events), now)

    def recover(self):
        switch.run('recover-codex')
        with guard.locked(read_only=True) as state:
            return state

    def seed_session(self):
        now = datetime.now(timezone.utc)
        folder = self.home / '.codex/sessions' / now.strftime('%Y/%m/%d')
        folder.mkdir(parents=True)
        path = folder / 'rollout-date-s.jsonl'
        path.write_text(json.dumps({'type': 'session_meta', 'payload':
            {'id': 's', 'source': 'vscode', 'originator': 'Codex Desktop'}}) + '\n' +
            json.dumps({'type': 'event_msg', 'timestamp': now.isoformat(), 'payload':
                {'type': 'task_started', 'turn_id': 'A'}}) + '\n' +
            json.dumps({'type': 'response_item', 'payload': {'message': 'private text'}}) + '\n')

    def test_first_install_registers_before_recovery_and_never_grants_trust(self):
        self.seed_session()
        switch.run('reconcile')
        with patch.object(history.SessionIndex, 'scan') as scan:
            self.assertFalse(history.enabled(self.recover()))
            scan.assert_not_called()
        switch.run('connect-codex')
        settings = self.hooks.with_name('config.toml')
        self.assertFalse(settings.exists())
        self.assertEqual(providers.configure(self.home, 'codex', 'status'), 'ready')
        state = self.recover()
        self.assertEqual(state['codexHistory'], 'ok')
        self.assertEqual(state['codexTrust'], 'review')
        self.assertNotIn('codex', state.get('checks', {}))
        self.assertEqual(state['active'][guard.key('s')]['turn'], guard.key('A'))
        self.assertNotIn('private text', json.dumps(state))
        guard.send.assert_called_with(True)
        self.assertFalse(settings.exists())

    def test_disabled_hooks_are_respected_and_custom_commands_preserved(self):
        self.seed_session()
        config = self.hooks.with_name('config.toml')
        config.write_text('[features]\nhooks = false\n')
        self.hooks.write_text('{"hooks":{"Stop":[{"hooks":[{"command":"custom"}]}]}}')
        original = self.hooks.read_bytes(), config.read_bytes()
        with self.assertRaises(RuntimeError):
            switch.run('connect-codex')
        self.assertEqual((self.hooks.read_bytes(), config.read_bytes()), original)
        config.write_text('[features]\nhooks = true\n')
        switch.run('connect-codex')
        self.assertTrue(self.recover()['active'])
        switch.run('disconnect-codex')
        self.assertEqual(json.loads(self.hooks.read_bytes()), json.loads(original[0]))
        with patch.object(history.SessionIndex, 'scan') as scan:
            state = self.recover()
            self.assertFalse(history.enabled(state))
            self.assertEqual(state['active'], {})
            scan.assert_not_called()

    def test_one_scan_no_timer_and_next_hooks_complete_restored_work(self):
        self.seed_session()
        switch.run('connect-codex')
        real = history.SessionIndex.scan
        with patch.object(history.SessionIndex, 'scan', autospec=True, side_effect=real) as scan:
            state = self.recover()
            self.assertEqual(scan.call_count, 1)
            self.assertEqual(len(state['active']), 1)
            guard.hook({'session_id':'s', 'turn_id':'A', 'hook_event_name':'Stop'})
            with patch.object(guard, 'owner', return_value=None):
                guard.hook({'session_id':'s', 'turn_id':'B', 'hook_event_name':'UserPromptSubmit'})
            guard.hook({'session_id':'s', 'turn_id':'B', 'hook_event_name':'Stop'})
            with guard.locked(read_only=True) as saved:
                self.assertEqual(saved['checks']['codex'], 'verified')
                self.assertFalse(saved['active'])
            with patch.object(switch, 'start_checked', return_value=123):
                switch.run('reconcile')
            self.assertEqual(scan.call_count, 1)

    def test_ordinary_update_keeps_all_registrations_and_manual_state(self):
        for tool in providers.PATHS:
            switch.run('connect-' + tool)
        paths = [self.home / relative for relative in providers.PATHS.values()]
        config = self.hooks.with_name('config.toml')
        config.write_text('[hooks.state.example]\ntrusted_hash = "unchanged"\n')
        paths.append(config)
        before = [(f.stat().st_ino, f.stat().st_mtime_ns, f.read_bytes()) for f in paths]
        with guard.locked() as state:
            state.update(manualUntil=-1, checks={'codex':'verified'}, graceMinutes=12)
        with patch.object(switch, 'start_checked', return_value=123), \
                patch.object(history.codex_trust, 'inspect_hooks',
                             return_value=history.codex_trust.uniform('trusted')):
            switch.run('reconcile')
            state = self.recover()
            self.assertEqual(state['codexTrust'], 'trusted')
            self.assertEqual(state['checks']['codex'], 'verified')
            self.assertEqual((state['manualUntil'], state['graceMinutes']), (-1, 12))
            for tool in providers.PATHS:
                switch.run('connect-' + tool)
        self.assertEqual(before, [(f.stat().st_ino, f.stat().st_mtime_ns, f.read_bytes()) for f in paths])

    def test_upgrade_existing_but_silent_hooks_and_restart(self):
        self.seed_session()
        self.assertEqual(providers.configure(self.home, 'codex', 'install'), 'ready')
        original = self.hooks.read_bytes()
        with guard.locked() as state:
            state.update(graceMinutes=17, paused=True, disabledProviders=['gemini'],
                         checks={'claude': 'verified'}, active={})
        for _ in range(2):
            with patch.object(switch, 'start_checked', return_value=123):
                switch.run('reconcile')
            state = self.recover()
            self.assertTrue(history.enabled(state))
            self.assertEqual(len(state['active']), 1)
            self.assertEqual(state['checks']['claude'], 'verified')
            self.assertEqual(state['graceMinutes'], 17)
            self.assertEqual(state['disabledProviders'], ['gemini'])
            self.assertTrue(state['paused'])
            self.assertEqual(self.hooks.read_bytes(), original)
        self.assertNotIn(unittest.mock.call(True), guard.send.call_args_list)

    def test_upgrade_does_not_reenable_explicit_opt_out(self):
        providers.configure(self.home, 'codex', 'install')
        for prefs in ({'disabledProviders': ['codex']}, {'codexHistoryEnabled': False}):
            with guard.locked() as state:
                state.clear()
                state.update(prefs)
            switch.run('reconcile')
            with patch.object(history.SessionIndex, 'scan') as scan:
                self.assertFalse(history.enabled(self.recover()))
                scan.assert_not_called()

    def test_two_tasks_close_and_last_actual_finish_begins_grace(self):
        self.scan({'s': open_turn(), 't': open_turn('B')})
        guard.send.assert_called_once_with(True)
        self.assertEqual(len(self.state['active']), 2)
        self.scan({'s': end_turn(), 't': open_turn('B')}, 124)
        self.assertEqual(self.state['until'], 0)
        self.scan({'s': end_turn(), 't': end_turn('B', 130)}, 145)
        self.assertFalse(self.state['active'])
        self.assertEqual(self.state['until'], 130 + guard.GRACE)
        self.assertNotIn('codex', self.state.get('checks', {}))
        self.assertEqual(guard.update(self.state, 130 + guard.GRACE, closed=True), 0)

    def test_failure_or_vanished_file_keeps_work_without_extending_deadline(self):
        self.scan({'s': open_turn()})
        for status in ('partial', 'unavailable', 'ok'):
            self.scan({}, 125, status)
            self.assertNotEqual(self.state['codexHistory'], 'ok')
            self.assertEqual(self.state['active'][guard.key('s')]['expires'], 110 + 7200)
        self.scan({'s': open_turn(last=130)}, 131)
        self.assertEqual(self.state['codexHistory'], 'ok')
        self.assertEqual(self.state['active'][guard.key('s')]['expires'], 130 + 7200)
        self.scan({}, 7331, 'unavailable')
        self.assertFalse(self.state['active'])
        self.assertEqual(self.state['codexHistory'], 'unavailable')

    def test_hook_overlap_progress_stale_stop_restart_and_manual_end(self):
        self.hook('UserPromptSubmit', 101)
        self.scan({'s': open_turn()})
        self.hook('UserPromptSubmit', 116)
        self.assertEqual(len(self.state['active']), 1)
        self.hook('PostToolUse', 117)
        self.scan({'s': open_turn()}, 118)
        self.assertEqual(self.state['active'][guard.key('s')]['lastActivity'], 117)
        self.hook('Stop', 119)
        self.scan({'s': open_turn()}, 120)
        self.assertFalse(self.state['active'])
        self.scan({'s': open_turn('B', 121, 121)}, 122)
        self.hook('Stop', 123)
        self.scan({'s': end_turn()}, 124)
        self.assertEqual(self.state['active'][guard.key('s')]['turn'], guard.key('B'))
        guard.ROOT.mkdir()
        self.state['manualUntil'] = -1
        guard.save_state(self.state)
        guard.finish_confirmed(guard.work_token(self.state['active']), 125)
        with guard.locked(read_only=True) as state:
            self.state = state
        self.scan({'s': open_turn('B', 121, 126)}, 127)
        self.assertFalse(self.state['active'])
        self.assertEqual(self.state['manualUntil'], -1)
        self.scan({'s': open_turn('C', 128, 128)}, 129)
        self.assertEqual(len(self.state['active']), 1)

    def test_late_scan_never_displaces_new_hook_or_other_tools(self):
        self.hook('UserPromptSubmit', 125, 'B')
        guard.update(self.state, 126, {'hook_event_name': 'BeforeAgent', 'session_id': 's',
                                     'turn_id': 'A'}, provider='gemini', closed=True)
        self.scan({'s': open_turn()}, 127)
        self.assertEqual(self.state['active'][guard.key('s')]['turn'], guard.key('B'))
        self.assertEqual(len(self.state['active']), 2)
        self.scan({'s': end_turn('B', 130, completed=False)}, 133)
        self.assertEqual(len(self.state['active']), 1)
        self.assertNotEqual(self.state['checks']['codex'], 'verified')

    def test_previous_finish_cannot_consume_a_new_session_only_start(self):
        for scanned in (False, True):
            self.state = {'codexHistoryEnabled': True}
            if scanned:
                self.scan({'s': open_turn(last=100)}, 101)
            self.hook('UserPromptSubmit', 104, None)
            self.scan({'s': ('A', 100, 101, 102, True)}, 105)
            self.assertTrue(self.state['active'][guard.key('s')]['sessionOnly'])
            if not scanned:
                self.assertNotEqual(self.state['checks']['codex'], 'verified')
            self.scan({'s': open_turn('B', 104, 105)}, 106)
            self.assertEqual(len(self.state['active']), 1)

    def test_next_hook_replaces_recovered_turn_without_a_second_scan(self):
        for pending in (None, 'B'):
            self.state = {'codexHistoryEnabled': True}
            self.scan({'s': open_turn()}, 110)
            before = guard.work_token(self.state['active'])
            self.hook('UserPromptSubmit', 120, pending)
            self.assertNotEqual(before, guard.work_token(self.state['active']))
            self.hook('Stop', 120.5)
            self.assertIn(guard.key('s'), self.state['active'])
            self.hook('Stop', 123, pending)
            self.assertEqual(self.state['active'], {})
            self.assertEqual(self.state['checks']['codex'], 'verified')

    def test_stop_during_scan_only_suppresses_that_session(self):
        self.hook('Stop', 115)
        self.scan({'s': open_turn(), 't': open_turn()}, 116)
        self.assertEqual(set(self.state['active']), {guard.key('t')})

    def test_out_of_order_prompt_and_stop_do_not_retire_recovered_turn(self):
        self.scan({'s': open_turn('B', 104, 104)}, 105)
        self.hook('UserPromptSubmit', 106, 'A')
        self.hook('Stop', 108, 'A')
        self.assertEqual(self.state['active'][guard.key('s')]['turn'], guard.key('B'))
        self.scan({'s': open_turn('B', 104, 110)}, 111)
        self.assertEqual(self.state['active'][guard.key('s')]['lastActivity'], 110)
        self.hook('Stop', 112, 'B')
        self.assertFalse(self.state['active'])

    def test_turnless_prompt_just_after_a_recovered_start(self):
        self.scan({'s': open_turn('A', 117, 117)}, 119)
        self.hook('UserPromptSubmit', 120, None)
        self.hook('Stop', 120.5, 'A')
        self.assertTrue(self.state['active'][guard.key('s')]['sessionOnly'])
        self.hook('Stop', 121, None)
        self.assertFalse(self.state['active'])

    def test_turnless_hook_uses_recovered_id_to_suppress_stale_snapshot(self):
        self.hook('UserPromptSubmit', 110, None)
        result = {'s': open_turn('A', 109, 110)}
        self.scan(result, 111)
        self.hook('Stop', 112, 'A')
        self.scan(result, 113)
        self.assertFalse(self.state['active'])

    def test_recheck_later_completed_turn_retires_orphaned_recovery(self):
        self.scan({'s': open_turn('A', 100, 105)}, 106)
        self.hook('UserPromptSubmit', 120, 'B')
        self.hook('Stop', 125, 'B')
        self.scan({'s': ('B', 120, 122, 125, True)}, 126)
        self.assertFalse(self.state['active'])
        self.assertEqual(self.state['until'], 125 + guard.GRACE)

    def test_history_never_verifies_hook_delivery(self):
        self.scan({'s': ('A', 90, 90, 91, True)}, 99)
        self.assertNotIn('codex', self.state.get('checks', {}))
        self.scan({'s': ('B', 100, 100, 100.4, True)}, 101)
        self.assertNotIn('codex', self.state.get('checks', {}))
        self.assertFalse(self.state['active'])
        guard.send.assert_not_called()

    def test_unavailable_at_first_scan_and_recovery_without_hook(self):
        switch.run('connect-codex')
        state = self.recover()
        self.assertEqual(state['codexHistory'], 'unavailable')
        guard.send.assert_not_called()
        self.seed_session()
        state = self.recover()
        self.assertEqual(state['codexHistory'], 'ok')
        self.assertTrue(state['active'])

    def test_event_checks_cleared_while_rechecking_and_disconnecting(self):
        switch.run('connect-codex')
        expected = dict.fromkeys(providers.EVENTS['codex'], 'trusted')
        expected['Stop'] = 'review'
        with patch.object(history.codex_trust, 'inspect_hooks', return_value=('review', expected)):
            self.assertEqual(self.recover()['codexHookChecks'], expected)

        def scan(now):
            with guard.locked(read_only=True) as current:
                self.assertEqual(current['codexHistory'], 'checking')
                self.assertNotIn('codexHookChecks', current)
            return 'ok', {}
        with patch.object(history.SessionIndex, 'scan', side_effect=scan):
            self.assertEqual(self.recover()['codexHookChecks'], dict.fromkeys(expected, 'review'))
        switch.run('disconnect-codex')
        with guard.locked(read_only=True) as current:
            self.assertNotIn('codexHookChecks', current)
            self.assertNotIn('codexTrust', current)

    def test_late_probe_cannot_overwrite_newer_disabled_or_disconnected_state(self):
        switch.run('connect-codex')
        def disable(home):
            self.hooks.with_name('config.toml').write_text('[features]\nhooks = false\n')
            self.recover()
            return history.codex_trust.uniform('trusted')
        with patch.object(history.codex_trust, 'inspect_hooks', side_effect=disable):
            state = self.recover()
            self.assertEqual(state['codexTrust'], 'disabled')
            self.assertEqual(state['codexHookChecks'], dict.fromkeys(providers.EVENTS['codex'], 'disabled'))
        self.hooks.with_name('config.toml').unlink()
        def disconnect(home):
            switch.run('disconnect-codex')
            return history.codex_trust.uniform('trusted')
        with patch.object(history.codex_trust, 'inspect_hooks', side_effect=disconnect):
            state = self.recover()
            self.assertNotIn('codexTrust', state)
            self.assertNotIn('codexHookChecks', state)

    def test_disconnect_during_scan_cannot_commit_or_request_power(self):
        switch.run('connect-codex')
        def scan(now):
            switch.run('disconnect-codex')
            return 'ok', {'s': open_turn('A', now, now)}
        with patch.object(history.SessionIndex, 'scan', side_effect=scan):
            state = self.recover()
        self.assertFalse(history.enabled(state))
        self.assertFalse(state.get('active'))
        guard.send.assert_not_called()
