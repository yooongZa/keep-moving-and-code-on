"""Temporary hooks and a temporary FIFO. No change to the live hook or pmset."""
import json
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

import codex_awake as guard
import provider_config as providers
import switch_bridge as switch


class Transition(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name)
        self.home = base / 'test user'
        self.home.mkdir()
        user = patch.object(Path, 'home', return_value=self.home)
        user.start()
        self.addCleanup(user.stop)
        self.root, self.service = base/'sessions', base/'service'
        self.root.mkdir()
        self.service.mkdir()
        self.pipe = self.service/'request'
        os.mkfifo(self.pipe)
        self.fd = os.open(self.pipe, os.O_RDONLY | os.O_NONBLOCK)
        self.pipe.chmod(0o200)
        self.addCleanup(os.close, self.fd)
        self.old, self.new, self.target = base/'old.py', base/'new.py', base/'hook.py'
        self.old.write_text('raise SystemExit("Do not run the original hook during tests")\n')
        self.target.write_bytes(self.old.read_bytes())
        # Redirect both paths in the child process before dispatching the command.
        child = switch.NEW.read_text().replace("if __name__ == '__main__':",
            "ROOT=Path(%r)\nSERVICE=Path(%r)\nlid_closed=lambda: False\n"
            "external_power=lambda: False\nensure_worker=lambda: None\nif __name__ == '__main__':" %
            (str(self.root), str(self.service)))
        self.new.write_text(child)
        self.state = self.root/'state.json'
        self.initial = {'active':{'chat-a':{'pid':os.getpid(),'turn':'a'},
                                 'chat-b':{'pid':os.getpid(),'turn':'b'}},'until':0}
        self.state.write_text(json.dumps(self.initial))
        lid = patch.object(guard, 'lid_closed', return_value=False)
        self.lid = lid.start()
        self.addCleanup(lid.stop)
        for module, name, val in [(guard,'ROOT',self.root), (guard,'SERVICE',self.service),
                                  (switch,'OLD',self.old),(switch,'NEW',self.new),(switch,'TARGET',self.target)]:
            p = patch.object(module, name, val)
            p.start()
            self.addCleanup(p.stop)
        self.workers = []
        self.addCleanup(self.cleanup)

    def cleanup(self):
        for p in self.workers:
            if p.poll() is None:
                p.terminate()
            p.wait(timeout=2)

    def test_legacy_ac_does_not_override_work_or_grace(self):
        with patch.object(subprocess, 'run') as run:
            for state in [self.initial, dict(active={},until=time.time()+1), dict(paused=True)]:
                self.state.write_text(json.dumps(state))
                switch.legacy_ac(True)
                switch.legacy_ac(False)
                self.assertEqual(json.loads(self.state.read_text()), state)
            run.assert_not_called()

    def test_legacy_ac_idle_signal_has_no_job_or_timer(self):
        idle = dict(active={},until=0)
        self.state.write_text(json.dumps(idle))
        with patch.object(Path, 'is_dir', return_value=True), patch.object(subprocess, 'run') as run:
            switch.legacy_ac(True)
            switch.legacy_ac(False)
            self.assertEqual([call.args[0][-1] for call in run.call_args_list], [
                'amphetamine://signal?name=Codex&state=on', 'amphetamine://signal?name=Codex&state=off'])
            self.assertEqual(json.loads(self.state.read_text()), idle)
            self.target.write_bytes(self.new.read_bytes())
            switch.legacy_ac(True)
            self.assertEqual(run.call_count, 2)

    def test_legacy_ac_waits_for_final_off(self):
        idle = dict(active={},until=0,worker=os.getpid())
        self.state.write_text(json.dumps(idle))
        with patch.object(Path, 'is_dir', return_value=True), patch.object(subprocess, 'run') as run:
            with self.assertRaisesRegex(RuntimeError, 'Waiting for the worker'):
                switch.legacy_ac(True)
            run.assert_not_called()

    def test_active_handoff(self):
        popen = subprocess.Popen
        def start(*args, **kwargs):
            child = popen(*args, **kwargs)
            self.workers.append(child)
            return child
        def verify_child(pid):
            if not pid:
                return False
            self.assertTrue(any(p.pid==pid and p.poll() is None for p in self.workers))
            return True
        for mode in ['auto', 'timed', 'grace']:
            if mode != 'auto':
                self.cleanup()
                self.initial.update(active={}, until=time.time()+637,
                                    manualUntil=time.time()+111 if mode == 'timed' else 0)
                self.target.write_bytes(self.old.read_bytes())
                self.state.write_text(json.dumps(self.initial))
            with patch.object(switch,'check_worker',side_effect=verify_child), \
                 patch.object(switch,'wait_state'), patch.object(subprocess,'Popen', side_effect=start):
                switch.swap(self.old,self.new)
            current = json.loads(self.state.read_text())
            self.assertEqual(guard.work_token(current['active']), guard.work_token(self.initial['active']))
            for chat, task in current['active'].items():
                self.assertEqual(task['pid'], self.initial['active'][chat]['pid'])
                self.assertEqual(task['expires'] - task['lastActivity'], guard.INACTIVITY_LIMIT)
            self.assertEqual(current['until'], 0)
            self.assertEqual(current['backend'], 'CodexLidGuard')
            self.assertEqual(current['last_signal'], 'on' if mode == 'timed' else 'off')
            self.assertEqual(bool(current.get('worker')), mode != 'grace')
            self.assertEqual(os.read(self.fd,32),{'auto':b'00','timed':b'11','grace':b'0'}[mode])
            self.assertEqual(self.target.stat().st_mode & 0o777,0o600)

    def test_no_handoff_if_lid_closed_during_upgrade(self):
        for closed in (True, None):
            self.lid.return_value = closed
            with self.assertRaisesRegex(RuntimeError, 'Open lid'):
                switch.swap(self.old,self.new)
            self.assertEqual(self.target.read_bytes(),self.old.read_bytes())
            self.assertEqual(json.loads(self.state.read_text()),self.initial)

    def test_no_switch_without_service(self):
        self.pipe.unlink()
        with self.assertRaisesRegex(RuntimeError,'Cannot reach service'):
            switch.swap(self.old,self.new)
        self.assertEqual(self.target.read_bytes(),self.old.read_bytes())
        self.assertEqual(json.loads(self.state.read_text()),self.initial)

    def test_worker_start_failure_restores_old_file(self):
        with patch.object(switch, 'wait_state'), patch.object(switch, 'start_worker', side_effect=OSError):
            with self.assertRaises(OSError):
                switch.swap(self.old, self.new)
        self.assertEqual(self.target.read_bytes(), self.old.read_bytes())
        self.assertEqual(json.loads(self.state.read_text()), self.initial)

    def test_idle_setup_will_not_start_a_worker(self):
        self.state.write_text(json.dumps(dict(active={}, until=0)))
        with patch.object(subprocess, 'Popen') as popen:
            self.assertFalse(switch.swap(self.old, self.new))
            popen.assert_not_called()
        self.assertEqual(self.target.read_bytes(), self.new.read_bytes())

    def test_setup_does_not_swap_when_restore_fails(self):
        with patch.object(switch, 'check_hook'), patch.object(switch, 'check_service'), \
             patch.object(switch, 'preflight', side_effect=RuntimeError('restore failed')):
            with self.assertRaisesRegex(RuntimeError, 'restore failed'):
                switch.run('setup')
        self.assertEqual(self.target.read_bytes(), self.old.read_bytes())

    def test_standalone_without_codex_or_amphetamine(self):
        self.target.unlink()
        self.old.unlink()
        self.state.unlink()
        with patch.object(switch, 'check_service'), patch.object(os, 'getuid', return_value=832), \
             patch.object(os, 'geteuid', return_value=832):
            switch.run('manual-1')
            timed = json.loads(self.state.read_text())
            self.assertTrue(time.time() < timed['manualUntil'] <= time.time()+60)
            self.assertEqual(timed['last_signal'], 'on')
            switch.run('manual-add-30')
            switch.run('manual-add-60')
            self.assertEqual(json.loads(self.state.read_text())['manualUntil'],
                             timed['manualUntil'] + 90 * 60)
            switch.run('manual-stop')
            switch.run('manual-unlimited')
            self.assertEqual(json.loads(self.state.read_text())['manualUntil'], -1)
            switch.run('pause')
            self.assertTrue(json.loads(self.state.read_text())['paused'])
        self.assertFalse((self.home/'.codex').exists())
        self.assertEqual(os.read(self.fd, 64), b'111010')

    def test_failed_manual_start_is_not_saved(self):
        self.pipe.unlink()
        with patch.object(guard, 'ensure_worker'), self.assertRaisesRegex(RuntimeError, 'unavailable'):
            guard.control('manual-60')
        self.assertEqual(json.loads(self.state.read_text()), self.initial)

    def test_upgrade_guards_and_exact_previous_version(self):
        with self.assertRaisesRegex(RuntimeError, 'Unknown previous'):
            switch.upgrade()
        digest = hashlib.sha256(self.old.read_bytes()).hexdigest()
        data = dict(owner='1', battery='90', thermalStop='0', lid='1', externalPower='1')
        self.state.write_text(json.dumps(dict(active={}, until=0)))
        with patch.object(switch, 'PREVIOUS_SHA', digest), patch.object(switch, 'check_service'), \
             patch.object(switch, 'machine', return_value=data):
            with self.assertRaisesRegex(RuntimeError, 'Open lid'):
                switch.upgrade()
            self.assertEqual(self.target.read_bytes(), self.old.read_bytes())
            data['lid'] = '0'
            switch.upgrade()
            switch.upgrade()
        self.assertEqual(self.target.read_bytes(), self.new.read_bytes())

    def test_setting_commands_only_run_bundled_hook(self):
        with patch.object(switch, 'check_hook', side_effect=AssertionError), patch.object(switch, 'check_service'), \
             patch.object(subprocess, 'run') as run:
            self.target.write_text('user customization')
            for action in ('manual-60', 'manual-unlimited', 'manual-stop', 'restore-manual',
                           'disable-claude', 'enable-codex', 'grace-0', 'grace-37', 'grace-1440', 'sync-lid'):
                switch.run(action)
                run.assert_called_with([sys.executable, '-IB', str(self.new), action], check=True, timeout=8)
            self.assertEqual(self.target.read_text(), 'user customization')

    def test_connect_only_enables_ready_tool(self):
        self.initial.update(disabledProviders=['claude', 'gemini'], manualUntil=-1)
        self.state.write_text(json.dumps(self.initial))
        path = self.home/providers.PATHS['claude']
        path.parent.mkdir()
        path.write_text('invalid configuration')
        with self.assertRaisesRegex(RuntimeError, 'Check tool'):
            switch.run('connect-claude')
        self.assertEqual(json.loads(self.state.read_text()), self.initial)
        path.write_text('{"other": true}')
        switch.run('connect-claude')
        self.assertEqual(json.loads(self.state.read_text()), dict(self.initial, disabledProviders=['gemini']))
        self.assertFalse((self.home/'.codex').exists())
        self.assertFalse((self.home/'.gemini').exists())
        self.assertEqual(providers.configure(self.home, 'claude', 'status'), 'ready')
        switch.run('disconnect-claude')
        self.assertEqual(json.loads(path.read_text()), {'other': True})
        self.assertEqual(json.loads(self.state.read_text()), self.initial)

    def test_repair_invalidates_only_the_rewritten_tool_check(self):
        for tool in ('claude', 'antigravity'):
            path = self.home / providers.PATHS[tool]
            switch.run('connect-' + tool)
            for missing in ('none', 'partial', 'missing'):
                with self.subTest(tool=tool, missing=missing):
                    active = {name: dict(provider=name, turn='turn', pid=os.getpid(), observedStart=True)
                              for name in ('claude', 'antigravity', 'codex')}
                    checks = {name: 'verified' for name in active}
                    expected = dict(active=active, checks=checks, manualUntil=-1, disabledProviders=[])
                    self.state.write_text(json.dumps(expected))
                    if missing == 'partial':
                        config = json.loads(path.read_text())
                        section = providers.NAME if tool == 'antigravity' else 'hooks'
                        del config[section]['Stop']
                        path.write_text(json.dumps(config))
                    elif missing == 'missing':
                        path.unlink()
                    self.assertEqual(providers.configure(self.home, tool, 'status'),
                                     'ready' if missing == 'none' else missing)
                    switch.run('connect-' + tool)
                    if missing != 'none':
                        del checks[tool]
                        del active[tool]['observedStart']
                    self.assertEqual(json.loads(self.state.read_text()), expected)
                    self.assertEqual(providers.configure(self.home, tool, 'status'), 'ready')

    def test_upgrade_failure_restores_known_commands_and_state(self):
        script = self.home/providers.LEGACY
        script.parent.mkdir(parents=True)
        script.write_bytes(b'reference')
        old = providers.hook_group(self.home, 'codex', legacy=True)
        config = {'hooks': {e: [old] for e in guard.EVENTS}, 'user': True}
        hooks = self.home/providers.PATHS['codex']
        hooks.write_text(json.dumps(config))
        with patch.object(providers, 'BUILD_18_SHA', hashlib.sha256(b'reference').hexdigest()), \
             patch.object(switch, 'start_checked', side_effect=RuntimeError('no worker')), \
             patch.object(guard, 'ensure_worker') as fallback:
            with self.assertRaisesRegex(RuntimeError, 'no worker'):
                switch.run('connect-codex')
            fallback.assert_called_once()
            self.assertEqual(json.loads(hooks.read_text()), config)
            self.assertEqual(json.loads(self.state.read_text()), self.initial)
            self.assertEqual(script.read_bytes(), b'reference')

    def test_upgrade_confirms_worker_before_releasing_hooks(self):
        # Start the bundled engine in a temporary home and FIFO.
        spawned = []
        real = subprocess.Popen
        def start(args, **kwargs):
            child = real(args, **kwargs)
            if args[-1] == 'worker':
                spawned.append(child)
                self.workers.append(child)
            return child
        with patch.object(subprocess, 'Popen', side_effect=start):
            switch.run('reconcile')
            first = json.loads(self.state.read_text())
            self.assertEqual(first['workerVersion'], guard.WORKER_VERSION)
            switch.run('reconcile')
            second = json.loads(self.state.read_text())
            self.assertEqual(first['active'], second['active'])
            self.assertEqual(len(spawned), 1)
            self.assertEqual(spawned[0].pid, second['worker'])

    def test_legacy_process_hands_off_its_lock_and_all_four_settings(self):
        # No real provider settings or service. The old process only holds
        # this fixture's lock. Reap it like launchd would after the handoff.
        script = self.home/providers.LEGACY
        script.parent.mkdir(parents=True)
        script.write_text("import fcntl, time\n"
                          "f = open('worker.lock', 'a+')\n"
                          "fcntl.flock(f, fcntl.LOCK_EX)\n"
                          "print('ready', flush=True)\n"
                          "time.sleep(30)\n")
        configs = {}
        for tool, relative in providers.PATHS.items():
            hooks = self.home/relative
            hooks.parent.mkdir(parents=True, exist_ok=True)
            old = providers.hook_group(self.home, tool, legacy=True)
            section = providers.NAME if tool == 'antigravity' else 'hooks'
            events = {e: [old] for e in providers.EVENTS[tool] if e not in guard.PROGRESS}
            configs[tool] = json.dumps({section: events, 'custom': 1})
            hooks.write_text(configs[tool])
        p = subprocess.Popen([sys.executable, '-B', '-I', str(script), 'worker'],
                             cwd=self.root, stdout=subprocess.PIPE)
        self.workers.append(p)
        with p.stdout:
            self.assertEqual(p.stdout.readline(), b'ready\n')
        reap = threading.Thread(target=p.wait, daemon=True)
        reap.start()
        self.initial.update(worker=p.pid, graceMinutes=17, manualUntil=time.time() + 1800)
        self.state.write_text(json.dumps(self.initial))
        real = subprocess.Popen

        def start(args, **kwargs):
            child = real(args, **kwargs)
            if args[-1] == 'worker':
                self.workers.append(child)
            return child

        with patch.object(switch, 'TARGET', script), patch.object(subprocess, 'Popen', side_effect=start), \
             patch.object(providers, 'BUILD_18_SHA', hashlib.sha256(script.read_bytes()).hexdigest()):
            for tool, relative in providers.PATHS.items():
                self.assertEqual(providers.configure(self.home, tool, 'status'), 'upgrade')
                switch.run('connect-' + tool)
                self.assertEqual(providers.configure(self.home, tool, 'status'), 'ready')
                hooks = self.home/relative
                self.assertEqual(json.loads(hooks.read_text())['custom'], 1)
                self.assertIn(configs[tool], [b.read_text() for b in hooks.parent.glob('*.bak')])
            switch.run('reconcile')
        reap.join(timeout=1)
        self.assertFalse(reap.is_alive())
        result = json.loads(self.state.read_text())
        self.assertEqual(len(self.workers), 2)
        self.assertEqual(result['worker'], self.workers[-1].pid)
        self.assertEqual(result['manualUntil'], self.initial['manualUntil'])
        self.assertEqual(result['graceMinutes'], 17)
        self.assertEqual(set(result['active']), set(self.initial['active']))
        self.assertTrue(all(job['expires'] > time.time() for job in result['active'].values()))

    def test_unidentified_worker_is_never_signalled(self):
        self.initial['worker'] = os.getpid()
        self.state.write_text(json.dumps(self.initial))
        with patch.object(guard, 'live', return_value=True), patch.object(os, 'kill') as kill:
            with self.assertRaises((RuntimeError, OSError, subprocess.SubprocessError)):
                switch.run('reconcile')
            kill.assert_not_called()
            self.assertEqual(json.loads(self.state.read_text()), self.initial)

    def test_disconnect_stops_only_selected_tool_and_ignores_late_hooks(self):
        self.initial['active']['chat-a']['provider'] = 'gemini'
        self.initial.update(manualUntil=-1)
        self.state.write_text(json.dumps(self.initial))
        switch.run('connect-gemini')
        with patch.object(guard, 'ensure_worker'), patch.object(guard, 'owner', return_value=None):
            switch.run('disconnect-gemini')
            guard.hook({'session_id': 'late', 'hook_event_name': 'BeforeAgent'}, 'gemini')
        current = json.loads(self.state.read_text())
        self.assertEqual(list(current['active']), ['chat-b'])
        self.assertEqual(current['manualUntil'], -1)
        self.assertEqual(current['last_signal'], 'on')

    def test_config_write_rolled_back_if_state_save_fails(self):
        path = self.home/providers.PATHS['gemini']
        with patch.object(guard, 'save_state', side_effect=OSError):
            with self.assertRaises(OSError):
                switch.run('connect-gemini')
            self.assertFalse(path.exists())
            path.write_text('{"key":1}')
            with self.assertRaises(OSError):
                switch.run('connect-gemini')
            self.assertEqual(path.read_text(), '{"key":1}')
            self.assertEqual(json.loads(self.state.read_text()), self.initial)

    def test_rollback_does_not_undo_other_user_edits(self):
        path = self.home/providers.PATHS['claude']
        def user_edit(state):
            path.write_text('{"user":true}')
            raise OSError
        with patch.object(guard, 'save_state', side_effect=user_edit), self.assertRaisesRegex(RuntimeError, 'rollback'):
            switch.run('connect-claude')
        self.assertEqual(path.read_text(), '{"user":true}')
        self.assertEqual(json.loads(self.state.read_text()), self.initial)

    def test_resume_unplug_timer_preserves_deadline_unless_power_returned(self):
        deadline = time.time() + 420
        with patch.object(guard, 'ensure_worker'), patch.object(switch, 'start_checked', return_value=1357) as start:
            for ac in (False, True):
                start.reset_mock()
                self.state.write_text(json.dumps({'unplugUntil': deadline}))
                with patch.object(guard, 'external_power', return_value=ac):
                    switch.run('reconcile')
                updated = json.loads(self.state.read_text())
                self.assertEqual(updated['unplugUntil'], 0 if ac else deadline)
                self.assertEqual(updated['last_signal'], 'off' if ac else 'on')
                self.assertEqual(start.call_count, 0 if ac else 1)

    def test_only_manual_timers_accept_confirmed_external_sleep_prevention(self):
        data = {'owner': '1', 'SleepDisabled': '1'}
        switch.check_power_state('preexisting', data, manual_timer=True)
        for status in ('thermal', 'low-battery', 'stale', 'external-change', 'wrong-owner'):
            with self.assertRaises(RuntimeError):
                switch.check_power_state(status, data, manual_timer=True)
        for invalid in ({'owner': '1'}, dict(data, owner='0'), dict(data, SleepDisabled='0')):
            with self.assertRaises(RuntimeError):
                switch.check_power_state('preexisting', invalid, manual_timer=True)
        with self.assertRaises(RuntimeError):
            switch.check_power_state('preexisting', data, manual_timer=False)
        with patch.object(switch, 'check_service') as check, patch.object(subprocess, 'run'):
            for action in ('manual-30', 'manual-unlimited', 'manual-extend', 'manual-add-60'):
                switch.run(action)
                check.assert_called_with(manual_timer=True)
            for action in ('unplug-10', 'resume'):
                switch.run(action)
                check.assert_called_with(manual_timer=False)

    def test_unplug_bridge_only_starts_with_trusted_service_and_can_stop_independently(self):
        self.state.write_text('{}')
        with patch.object(switch, 'check_service', side_effect=RuntimeError('missing')):
            with self.assertRaisesRegex(RuntimeError, 'missing'):
                switch.run('unplug-10')
        with patch.object(switch, 'check_service') as check:
            switch.run('unplug-20')
            remaining = json.loads(self.state.read_text())['unplugUntil'] - time.time()
            self.assertTrue(1190 < remaining <= 1200)
            switch.run('unplug-stop')
            self.assertEqual(json.loads(self.state.read_text())['unplugUntil'], 0)
            check.assert_called_once()

    def test_cleanup_rechecks_activity_under_lock_before_any_hook_edit(self):
        switch.run('connect-codex')
        path = self.home / providers.PATHS['codex']
        before = path.read_bytes()
        for busy in [self.initial, dict(manualUntil=-1), dict(manualUntil=time.time()+8),
                     dict(until=time.time()+9), dict(unplugUntil=time.time()+600)]:
            self.state.write_text(json.dumps(busy))
            with patch.object(providers, 'configure') as configure, self.assertRaisesRegex(RuntimeError, 'Finish'):
                switch.run('cleanup')
            configure.assert_not_called()
            self.assertEqual(path.read_bytes(), before)
            self.assertEqual(json.loads(self.state.read_text()), busy)

    def test_cleanup_rolls_back_conflict_then_removes_expired_timers_and_own_hooks_only(self):
        self.initial.update(active={}, until=time.time()-1, manualUntil=time.time()-1, graceMinutes=43)
        self.state.write_text(json.dumps(self.initial))
        for provider in providers.PATHS:
            switch.run('connect-' + provider)
        before = {p: (self.home/path).read_bytes() for p, path in providers.PATHS.items()}
        state = self.state.read_bytes()
        gemini = self.home/providers.PATHS['gemini']
        gemini.write_bytes(before['gemini'].replace(b'5000', b'1200'))
        with self.assertRaisesRegex(RuntimeError, 'gemini'):
            switch.run('cleanup')
        self.assertEqual(self.state.read_bytes(), state)
        for p in ('codex', 'claude', 'antigravity'):
            self.assertEqual((self.home/providers.PATHS[p]).read_bytes(), before[p])
        gemini.write_bytes(before['gemini'])
        switch.run('cleanup')
        state = json.loads(self.state.read_text())
        self.assertEqual((state['manualUntil'], state['until'], state['active']), (0, 0, {}))
        self.assertEqual(state['graceMinutes'], 43)
        self.assertEqual(state['disabledProviders'], sorted(providers.PATHS))
        self.assertEqual(os.read(self.fd, 64), b'0')
        for path in providers.PATHS.values():
            self.assertEqual(json.loads((self.home/path).read_text()), {})

    def test_local_change_preserved(self):
        self.target.write_text('another change')
        with self.assertRaisesRegex(RuntimeError,'overwrite'):
            switch.swap(self.old,self.new)
        self.assertEqual(self.target.read_text(),'another change')

    def test_no_takeover_of_other_worker(self):
        self.initial['worker'] = os.getpid()
        self.state.write_text(json.dumps(self.initial))
        with patch.object(subprocess, 'check_output', return_value="different worker"), \
             patch.object(os,'kill',return_value=None) as kill:
            with self.assertRaisesRegex(RuntimeError,'identity'):
                switch.swap(self.old,self.new)
            kill.assert_called_once_with(os.getpid(), 0)
        self.assertEqual(self.target.read_bytes(),self.old.read_bytes())

if __name__ == '__main__':
    unittest.main()
