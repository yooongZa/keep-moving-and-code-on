"""Exercise combined work, pause and manual timers without touching a live hook."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import codex_awake as guard


def event(name, turn=None):
    return {'hook_event_name': name, 'session_id': 'same-session', 'turn_id': turn,
            'prompt': 'never store this prompt'}


def antigravity(name):
    return {'hookEventName': name, 'conversationId': 'same-session',
            'lastAssistantMessage': 'never store this answer'}


class LidProbe(unittest.TestCase):
    def test_antigravity_ide_plugin_owns_the_task_instead_of_the_shell(self):
        with patch.object(os, 'getppid', return_value=300), patch.object(subprocess, 'run') as run:
            run.side_effect = [subprocess.CompletedProcess([], 0, '200 /bin/sh'),
                               subprocess.CompletedProcess([], 0,
                                   '100 /Applications/Antigravity IDE.app/Contents/Frameworks/'
                                   'Antigravity IDE Helper (Plugin).app/Contents/MacOS/Antigravity IDE Helper (Plugin)')]
            self.assertEqual(guard.owner('antigravity'), 200)

    def test_check_reports_only_explicit_lid_values(self):
        with patch.object(subprocess, 'check_output') as run:
            for answer, expected in [('1', True), ('0', False), ('-1', None), ('', None)]:
                run.return_value = 'owner=1 battery=99 lid=' + answer + ' externalPower=0\n'
                self.assertIs(guard.lid_closed(), expected)
            self.assertEqual(run.call_args.args[0], [guard.HELPER, '--check'])
            self.assertLessEqual(run.call_args.kwargs['timeout'], 1)
            for error in [OSError(), subprocess.TimeoutExpired('check', 0.5),
                          subprocess.CalledProcessError(1, 'check')]:
                run.side_effect = error
                self.assertIsNone(guard.lid_closed())


class WorkModes(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.now = 100
        self.signals = []
        self.closed = True
        self.ac = False

        def send(enabled):
            self.signals.append((self.now, enabled))
            return True

        for p in (patch.object(guard, 'ROOT', self.root), patch.object(guard, 'SERVICE', self.root),
                  patch.object(guard, 'ensure_worker'), patch.object(guard, 'send', send),
                  patch.object(guard, 'lid_closed', side_effect=lambda: self.closed),
                  patch.object(guard, 'external_power', side_effect=lambda: self.ac),
                  patch.object(guard, 'owner', return_value=os.getpid()),
                  patch.object(guard.time, 'time', side_effect=lambda: self.now)):
            p.start()
            self.addCleanup(p.stop)

    def state(self):
        return json.loads((self.root / 'state.json').read_text())

    def test_unplug_choices_count_down_across_lid_changes_without_extending(self):
        for minutes in (10, 20, 30):
            self.closed = False
            end = self.now + 60 * minutes
            self.assertTrue(guard.control(f'unplug-{minutes}'))
            self.assertEqual(self.state()['unplugStartedAt'], self.now)
            self.assertEqual(self.state()['unplugUntil'], end)
            self.assertTrue(self.signals[-1][1])
            self.assertFalse(self.state().get('manualUntil'))
            self.now += 9
            self.closed = True
            guard.control('sync-lid')
            guard.control('unplug-30')
            self.assertEqual(self.state()['unplugStartedAt'], self.now - 9)
            self.assertEqual(self.state()['unplugUntil'], end)
            self.assertEqual(guard.update(self.state(), end - 1), 1)
            self.now = end
            guard.control('sync-lid')
            self.assertFalse(self.signals[-1][1])
            self.assertEqual(self.state()['unplugUntil'], 0)
            self.assertNotIn('unplugStartedAt', self.state())
        for invalid in ('0', '15', '60', 'unlimited'):
            with self.assertRaises(ValueError):
                guard.control('unplug-' + invalid)

    def test_unplug_rechecks_power_and_all_conflicting_requests(self):
        for self.ac in (None, True):
            guard.control('unplug-10')
            self.assertFalse(self.state().get('unplugUntil'))
        self.ac = False
        for setup in ('pause', 'manual-15', 'manual-unlimited'):
            guard.control(setup)
            before = self.state()
            guard.control('unplug-10')
            self.assertEqual(before, self.state())
            guard.control('resume' if setup == 'pause' else 'manual-stop')
        for action in ('UserPromptSubmit', 'Stop'):
            guard.hook(event(action, 'one'))
            before = self.state()
            guard.control('unplug-20')
            self.assertEqual(before, self.state())

    def test_unplug_yields_to_work_and_never_restores_after_task_finishes(self):
        guard.control('unplug-20')
        self.signals.clear()
        guard.hook(event('UserPromptSubmit', 'one'))
        self.assertEqual(self.state()['unplugUntil'], 0)
        self.assertNotIn('unplugStartedAt', self.state())
        guard.control('unplug-stop')  # A concurrent reconnect only ends this timer.
        self.assertEqual(len(self.state()['active']), 1)
        self.assertFalse(any(not on for _, on in self.signals))
        self.now += 30
        guard.hook(event('Stop', 'one'))
        self.assertEqual(self.state()['until'], self.now + guard.GRACE)
        self.assertEqual(self.state()['unplugUntil'], 0)

    def test_manual_timer_replaces_unplug_and_survives_replug(self):
        guard.control('unplug-20')
        self.now += 15
        guard.control('manual-30')
        self.ac = True
        guard.control('unplug-stop')
        self.assertEqual(self.state()['manualUntil'], self.now + 1800)
        self.assertEqual(self.state()['manualStartedAt'], self.now)
        self.assertNotIn('unplugStartedAt', self.state())
        self.assertEqual(self.state()['unplugUntil'], 0)
        self.assertTrue(all(on for _, on in self.signals))

    def test_unplug_stops_on_cancel_pause_or_restored_ac_even_without_menu(self):
        for method in ('unplug-stop', 'pause', 'sync-lid'):
            self.ac = False
            guard.control('unplug-10')
            self.assertTrue(self.signals[-1][1])
            self.ac = method == 'sync-lid'
            guard.control(method)
            self.assertEqual(self.state()['unplugUntil'], 0)
            self.assertNotIn('unplugStartedAt', self.state())
            self.assertFalse(self.signals[-1][1])
            guard.control('resume')
            self.assertFalse(self.signals[-1][1])

    def test_extend_starts_new_progress_only_without_a_live_timer(self):
        self.now = 100.25
        guard.control('manual-extend')
        self.assertEqual(self.state()['manualStartedAt'], self.now)
        self.now += 10
        guard.control('manual-extend')
        self.assertEqual(self.state()['manualStartedAt'], 100.25)
        self.assertEqual(self.state()['manualUntil'], self.now + 3600)
        self.now += 3600
        guard.control('manual-extend')
        self.assertEqual(self.state()['manualStartedAt'], self.now)
        self.assertEqual(self.state()['manualUntil'], self.now + 3600)

    def test_legacy_timers_do_not_get_invented_start_times(self):
        with guard.locked() as state:
            state['manualUntil'] = self.now + 300
        for command in ('manual-extend', 'manual-add-30', 'manual-add-60'):
            guard.control(command)
            self.assertNotIn('manualStartedAt', self.state())
        self.assertEqual(self.state()['manualUntil'], self.now + 9000)
        guard.control('manual-stop')
        with guard.locked() as state:
            state['unplugUntil'] = self.now + 300
        guard.control('sync-lid')
        self.assertNotIn('unplugStartedAt', self.state())
        self.assertEqual(self.state()['unplugUntil'], self.now + 300)

    def test_extension_never_shortens_manual_or_changes_task_deadline(self):
        guard.hook(event('UserPromptSubmit', 'task'))
        deadline = next(iter(self.state()['active'].values()))['expires']
        self.now = deadline - 600
        for mode, expected in [('5', self.now + 3600), ('120', self.now + 7200), ('unlimited', -1)]:
            guard.control('manual-' + mode)
            guard.control('manual-extend')
            self.assertEqual(self.state()['manualUntil'], expected)
            self.assertEqual(next(iter(self.state()['active'].values()))['expires'], deadline)

    def test_add_time_uses_exact_manual_deadline_without_changing_work(self):
        guard.hook(event('UserPromptSubmit', 'task'))
        active = self.state()['active']
        self.now = 100.25
        guard.control('manual-15')
        self.now += 37.5
        guard.control('manual-add-30')
        self.assertEqual(self.state()['manualUntil'], 100.25 + 45 * 60)
        self.now += 13
        guard.control('manual-add-60')
        self.assertEqual(self.state()['manualUntil'], 100.25 + 105 * 60)
        self.assertEqual(self.state()['manualStartedAt'], 100.25)
        self.assertEqual(self.state()['active'], active)

    def test_reselecting_duration_replaces_only_the_manual_deadline(self):
        self.closed = False
        guard.hook(event('UserPromptSubmit', 'task'))
        active = self.state()['active']
        self.signals.clear()
        for value, seconds in [('60', 3600), ('15', 900), ('unlimited', -1), ('37', 2220)]:
            self.now += 31
            guard.control('manual-' + value)
            self.assertEqual(self.state()['manualUntil'], -1 if seconds < 0 else self.now + seconds)
            if seconds < 0:
                self.assertNotIn('manualStartedAt', self.state())
            else:
                self.assertEqual(self.state()['manualStartedAt'], self.now)
            self.assertEqual(self.state()['active'], active)
            self.assertTrue(self.signals[-1][1])
            self.closed = not self.closed
        self.assertEqual([on for _, on in self.signals], [True] * 4)
        guard.control('manual-stop')
        self.assertEqual(self.state()['active'], active)
        self.assertEqual(self.state()['manualUntil'], 0)
        self.assertNotIn('manualStartedAt', self.state())

    def test_manual_timer_survives_lid_changes_then_expires_without_tasks(self):
        guard.control('manual-30')
        deadline = self.now + 1800
        for closed in (False, True, False, True):
            self.now += 75
            self.closed = closed
            guard.control('sync-lid')
            self.assertEqual(self.state()['manualUntil'], deadline)
            self.assertTrue(self.signals[-1][1])
        self.now = deadline
        guard.control('sync-lid')
        self.assertEqual(self.state()['manualUntil'], 0)
        self.assertNotIn('manualStartedAt', self.state())
        self.assertFalse(self.signals[-1][1])

    def test_add_time_caps_remaining_day_and_never_shortens(self):
        guard.control('manual-1430')
        guard.control('manual-add-30')
        limit = self.now + 1440 * 60
        self.assertEqual(self.state()['manualUntil'], limit)
        self.now -= 1  # Clock moved back since the last command.
        guard.control('manual-add-60')
        self.assertEqual(self.state()['manualUntil'], limit)

    def test_add_time_only_changes_running_finite_timers(self):
        for mode, elapsed, expected in [('stop', 0, 0), ('1', 60, 0), ('1', 61, 0),
                                        ('unlimited', 0, -1)]:
            guard.control('manual-' + mode)
            self.now += elapsed
            guard.control('manual-add-30')
            self.assertEqual(self.state()['manualUntil'], expected)
        guard.control('manual-15')
        guard.control('pause')
        guard.control('manual-add-60')
        self.assertEqual(self.state()['manualUntil'], self.now + 900)
        self.assertTrue(self.state()['paused'])
        with self.assertRaises(ValueError):
            guard.control('manual-add-15')

    def test_open_or_unknown_lid_tracks_jobs_without_starting_grace(self):
        for self.closed in (False, None):
            self.signals.clear()
            guard.hook(event('UserPromptSubmit'))
            self.assertTrue(guard.control('sync-lid'))
            self.assertEqual(len(self.state()['active']), 1)
            self.assertEqual(self.state()['last_signal'], 'off')
            guard.hook(event('Stop'))
            self.assertEqual(self.state()['until'], 0)
            self.assertTrue(guard.control('sync-lid'))
            self.assertFalse(any(on for _, on in self.signals))
            self.closed = True
            guard.control('sync-lid')
            self.assertFalse(self.signals[-1][1])

    def test_reopen_keeps_work_but_discards_grace_until_next_job(self):
        self.closed = False
        guard.hook(event('BeforeAgent'), 'gemini')
        guard.control('sync-lid')
        self.closed = True
        guard.control('sync-lid')
        self.closed = False
        guard.control('sync-lid')
        self.assertEqual(len(self.state()['active']), 1)
        self.closed = True
        guard.control('sync-lid')
        self.assertEqual([on for _, on in self.signals], [False, True, False, True])
        guard.hook(event('AfterAgent'), 'gemini')
        self.assertEqual(self.state()['until'], 1300)
        self.now += 120
        self.closed = False
        guard.control('sync-lid')
        self.assertEqual(self.state()['until'], 0)
        self.closed = True
        guard.control('sync-lid')
        self.assertEqual(self.signals[-2:], [(220, False), (220, False)])

    def test_sync_lid_does_not_cut_manual_time_or_bypass_pause(self):
        guard.hook(event('UserPromptSubmit'))
        guard.control('manual-unlimited')
        guard.hook(event('Stop'))
        self.closed = False
        guard.control('sync-lid')
        self.assertEqual(self.state()['manualUntil'], -1)
        self.assertEqual(self.state()['until'], 0)
        self.closed = None
        guard.control('sync-lid')
        self.assertEqual(self.signals[-2:], [(100, True), (100, True)])
        guard.control('pause')
        self.closed = True
        guard.control('sync-lid')
        self.assertFalse(self.signals[-1][1])
        guard.control('resume')
        self.assertTrue(self.signals[-1][1])
        guard.control('manual-stop')
        self.assertFalse(self.signals[-1][1])

    def test_open_worker_avoids_redundant_release_during_preclose(self):
        self.closed = False
        guard.hook(event('UserPromptSubmit'))
        guard.control('sync-lid')
        self.signals.clear()

        def tick(delay):
            self.now += delay
            self.assertLessEqual(self.now, 220)
            if self.now == 220:
                # No second periodic off at 160. Explicit cancellation sends it.
                self.assertEqual(self.signals, [(100, False)])
                guard.control('sync-lid')
                guard.hook(event('Stop'))

        with patch.object(guard.time, 'sleep', side_effect=tick):
            guard.worker()
        self.assertEqual(self.signals, [(100, False), (220, False), (220, False)])
        self.assertNotIn('worker', self.state())

    def test_manual_deadline_while_open_job_keeps_worker_running(self):
        self.closed = False
        guard.control('manual-1')
        self.now += 15
        guard.hook(event('UserPromptSubmit'))

        def tick(delay):
            self.now += delay
            self.assertIn(self.now, (160, 220))
            if self.now == 220:
                self.assertEqual(self.signals[-1], (160, False))
                self.assertTrue(self.state()['active'])
                self.assertEqual(self.state()['manualUntil'], 0)
                guard.hook(event('Stop'))

        with patch.object(guard.time, 'sleep', side_effect=tick):
            guard.worker()
        self.assertEqual(self.state()['until'], 0)
        self.assertNotIn('worker', self.state())

    def test_simultaneous_deadlines_release_once(self):
        guard.control('grace-1')
        guard.hook(event('UserPromptSubmit'))
        guard.control('manual-1')
        guard.hook(event('Stop'))
        self.assertEqual(self.state()['until'], 160)
        self.now += 15

        def tick(delay):
            self.now += delay
            self.assertEqual(self.now, 160)

        with patch.object(guard.time, 'sleep', side_effect=tick):
            guard.worker()
        self.assertEqual(self.signals, [(100, True), (115, True), (160, False)])
        self.assertNotIn('worker', self.state())

    def test_provider_isolation_and_last_stop(self):
        guard.hook(event('UserPromptSubmit', 'turn-secret'))
        guard.hook(event('UserPromptSubmit', 'turn-secret'), 'claude')
        guard.hook(event('BeforeAgent'), 'gemini')
        guard.hook(antigravity('PreInvocation'), 'antigravity')
        guard.hook(antigravity('PreInvocation'), 'antigravity')
        state = self.state()
        self.assertEqual(len(state['active']), 4)
        for secret in ('same-session', 'turn-secret', 'never store'):
            self.assertNotIn(secret, json.dumps(state))
        self.now = 150
        guard.hook(event('Stop', 'turn-secret'))
        guard.hook(event('StopFailure'), 'claude')
        guard.hook(event('AfterAgent'), 'gemini')
        self.assertEqual(self.state()['until'], 0)
        self.assertEqual(len(self.state()['active']), 1)
        self.now = 250
        guard.hook(antigravity('Stop'), 'antigravity')
        self.assertEqual(self.state()['until'], 1450)
        self.now = 400
        guard.hook(event('SessionEnd'), 'gemini')
        self.assertEqual(self.state()['until'], 1450)

    def test_stop_and_session_end(self):
        for provider, start, end in [('claude', 'UserPromptSubmit', 'Stop'),
                                     ('claude', 'UserPromptSubmit', 'Interrupt'),
                                     ('claude', 'UserPromptSubmit', 'SessionEnd'),
                                     ('gemini', 'BeforeAgent', 'SessionEnd')]:
            with self.subTest(end=end, provider=provider):
                guard.hook(event(start, 'current'), provider)
                guard.hook(event('Stop', 'old'), provider)
                self.assertEqual(len(self.state()['active']), 1)
                guard.hook(event(end), provider)
                self.assertEqual(self.state()['active'], {})

    def test_claude_background_but_not_scheduled_work(self):
        guard.hook(event('UserPromptSubmit'), 'claude')
        guard.hook(dict(event('Stop'), background_tasks=[{'id': 'test'}]), 'claude')
        job = next(iter(self.state()['active'].values()))
        self.assertEqual(job['expires'], self.now + guard.INACTIVITY_LIMIT)
        guard.hook(dict(event('Stop'), background_tasks=[], session_crons=['scheduled']), 'claude')
        self.assertFalse(self.state()['active'])
        self.assertEqual(self.state()['until'], self.now + guard.GRACE)

    def test_antigravity_background_until_idle_or_timeout(self):
        guard.hook(antigravity('PreInvocation'), 'antigravity')
        background = dict(antigravity('Stop'), fullyIdle=False)
        guard.hook(background, 'antigravity')
        self.now += 600
        guard.hook(background, 'antigravity')
        state = self.state()
        self.assertEqual(state['until'], 0)
        deadline = self.now + guard.INACTIVITY_LIMIT
        self.assertEqual(next(iter(state['active'].values()))['expires'], deadline)
        guard.update(state, deadline)
        self.assertEqual(state['until'], deadline + guard.GRACE)
        self.assertFalse(state['active'])
        self.now += 60
        guard.hook(dict(antigravity('Stop'), fullyIdle=True), 'antigravity')
        self.assertFalse(self.state()['active'])
        self.assertEqual(self.state()['until'], self.now + guard.GRACE)

    def test_lost_owner_and_missing_stop(self):
        with patch.object(guard, 'owner', side_effect=subprocess.TimeoutExpired('ps', 0.4)):
            guard.hook(event('BeforeAgent'), 'gemini')
        state = self.state()
        self.assertEqual(guard.update(state, self.now + guard.INACTIVITY_LIMIT - 1), 1)
        self.assertEqual(len(state['active']), 1)
        guard.update(state, self.now + guard.INACTIVITY_LIMIT)
        self.assertFalse(state['active'])
        self.assertEqual(state['until'], self.now + guard.INACTIVITY_LIMIT + guard.GRACE)

    def test_exit_without_stop(self):
        guard.hook(event('UserPromptSubmit'), 'claude')
        with patch.object(guard, 'live', return_value=False):
            state = self.state()
            guard.update(state, 500)
            self.assertFalse(state['active'])
            self.assertEqual(state['until'], 1700)

    def test_disable_and_reenable_one_provider_with_legacy_state(self):
        with guard.locked() as state:
            state['active'] = {'old': {'pid': None, 'turn': 'old'}}
        guard.hook(event('BeforeAgent'), 'gemini')
        guard.control('disable-codex')
        self.assertEqual(self.state()['disabledProviders'], ['codex'])
        self.assertNotIn('old', self.state()['active'])
        guard.hook(event('UserPromptSubmit'))
        self.assertEqual(len(self.state()['active']), 1)
        self.assertEqual(self.state()['until'], 0)
        guard.control('disable-gemini')
        self.assertEqual(self.state()['until'], 1300)
        self.now = 200
        guard.control('enable-codex')
        guard.hook(event('UserPromptSubmit'))
        self.assertEqual(self.state()['disabledProviders'], ['gemini'])
        self.assertEqual(self.state()['until'], 0)

    def test_confirmation_cannot_clear_new_session_only_turn_or_manual_time(self):
        guard.control('manual-unlimited')
        guard.hook(event('BeforeAgent'), 'gemini')
        snapshot = guard.work_token(self.state()['active'])
        guard.hook(event('BeforeAgent'), 'gemini')
        with self.assertRaises(RuntimeError):
            guard.finish_confirmed(snapshot, self.now)
        guard.finish_confirmed(guard.work_token(self.state()['active']), self.now)
        self.assertEqual(self.state()['manualUntil'], -1)
        self.assertEqual(self.state()['until'], 1300)
        self.now = 1350
        guard.control('manual-stop')
        self.assertEqual(self.signals[-1], (1350, False))

    def test_worker_expires_manual_only_at_exact_deadline(self):
        guard.control('manual-2')
        self.assertEqual(self.state()['manualUntil'], 220)
        self.now = 103

        def advance(seconds):
            self.assertGreater(seconds, 0)
            self.assertLess(self.now, 220)
            self.now += seconds

        with patch.object(guard.time, 'sleep', side_effect=advance):
            guard.worker()
        self.assertEqual(self.signals, [(100, True), (103, True), (163, True), (220, False)])
        self.assertEqual(self.state()['manualUntil'], 0)
        self.assertFalse(self.state().get('until'))

    def test_pause_resume_stop_and_grace(self):
        guard.control('manual-unlimited')
        guard.hook(event('BeforeAgent'), 'gemini')
        guard.control('pause')
        guard.control('manual-1440')
        self.assertEqual(self.state()['manualUntil'], 86500)
        guard.control('resume')
        guard.control('manual-stop')
        self.assertEqual([on for _, on in self.signals], [True, False, False, True, True])
        guard.hook(event('AfterAgent'), 'gemini')
        self.now = 1150
        guard.control('manual-1')
        self.assertEqual(guard.update(self.state(), 1210), 60)
        guard.control('manual-stop')
        self.assertTrue(self.signals[-1][1])
        self.assertEqual(self.state()['until'], 1300)
        self.assertEqual(guard.update(self.state(), 1300), 0)

    def test_hook_reactivates_immediately_while_stopped_worker_is_asleep(self):
        guard.control('manual-unlimited')
        with guard.locked() as state:
            state['worker'] = os.getpid()
        guard.control('manual-stop')
        self.now += 1
        guard.hook(event('BeforeAgent'), 'gemini')
        self.assertEqual(self.signals, [(100, True), (100, False), (101, True)])
        guard.control('pause')
        guard.hook(event('UserPromptSubmit'))
        self.assertEqual(self.signals[-1], (101, False))

    def test_invalid_actions_leave_state_and_signals_alone(self):
        guard.control('manual-15')
        before = self.state()
        for bad in ('manual-0', 'manual-1441', 'manual-1.5', 'manual--1', 'disable-any',
                    'grace-', 'grace--1', 'grace-1441', 'grace-1.5', 'grace-unlimited'):
            with self.assertRaises(ValueError):
                guard.control(bad)
        self.assertEqual(self.state(), before)
        self.assertEqual(self.signals, [(100, True)])

    def test_legacy_or_invalid_grace_defaults_to_twenty_minutes(self):
        self.assertEqual(guard.grace_seconds({}), 1200)
        for value in (None, '5', True, 1.5, -1, 1441):
            self.assertEqual(guard.grace_seconds({'graceMinutes': value}), 1200)
        guard.control('grace-1440')
        self.assertEqual(guard.grace_seconds(self.state()), 86400)

    def test_custom_grace_applies_to_every_finish_path(self):
        guard.control('grace-7')
        for finish in ('Stop', 'Interrupt', 'SessionEnd', 'disable', 'exit', 'confirmed'):
            with self.subTest(finish=finish):
                guard.hook(event('UserPromptSubmit'))
                self.assertEqual(self.state()['until'], 0)
                self.now += 10
                if finish == 'disable':
                    guard.control('disable-codex')
                    guard.control('enable-codex')
                elif finish == 'exit':
                    with patch.object(guard, 'live', return_value=False), guard.locked() as state:
                        guard.update(state, self.now)
                elif finish == 'confirmed':
                    guard.finish_confirmed(guard.work_token(self.state()['active']), self.now)
                else:
                    guard.hook(event(finish))
                self.assertFalse(self.state()['active'])
                self.assertEqual(self.state()['until'], self.now + 420)

    def test_edit_running_wait_keeps_original_finish_and_never_revives(self):
        guard.hook(event('UserPromptSubmit'))
        guard.hook(event('Stop'))
        self.assertNotIn('graceMinutes', self.state())
        self.now += 61
        guard.control('grace-5')
        self.assertEqual(self.state()['until'], 400)
        self.now += 20
        guard.control('grace-30')
        self.assertEqual(self.state()['until'], 1900)
        guard.control('grace-1')
        self.assertEqual(self.state()['until'], 0)
        self.assertFalse(self.signals[-1][1])
        guard.control('grace-120')
        self.assertEqual(guard.update(self.state(), self.now), 0)
        with guard.locked() as state:
            state['until'] = self.now
        guard.control('grace-1440')
        self.assertEqual(guard.update(self.state(), self.now), 0)

    def test_zero_grace_stops_only_the_last_job_immediately(self):
        guard.hook(event('UserPromptSubmit'))
        guard.hook(event('BeforeAgent'), 'gemini')
        guard.control('grace-0')
        guard.hook(event('Interrupt'))
        self.assertEqual(self.signals, [(100, True)])
        self.now += 1
        guard.hook(event('AfterAgent'), 'gemini')
        self.assertEqual(self.signals[-1], (101, False))
        self.assertEqual(self.state()['until'], 0)
        guard.hook(event('AfterAgent'), 'gemini')
        guard.worker()
        self.assertEqual(len(self.signals), 2)
        self.now += 1
        guard.hook(event('UserPromptSubmit'))
        guard.finish_confirmed(guard.work_token(self.state()['active']), self.now)
        self.assertEqual(self.signals[-1], (102, False))

    def test_stop_and_zero_setting_release_once_in_either_lock_order(self):
        for stop_first in (True, False):
            guard.control('grace-20')
            guard.hook(event('UserPromptSubmit'))
            self.signals.clear()
            if stop_first:
                guard.hook(event('Stop'))
                guard.control('grace-0')
            else:
                guard.control('grace-0')
                guard.hook(event('Stop'))
            guard.control('grace-5')
            self.assertEqual(self.state()['until'], 0)
            self.assertEqual([on for _, on in self.signals].count(False), 1)

    def test_zero_grace_keeps_manual_time_and_pause(self):
        guard.control('manual-15')
        guard.hook(event('BeforeAgent'), 'gemini')
        guard.hook(event('AfterAgent'), 'gemini')
        guard.control('grace-0')
        self.assertEqual(self.state()['until'], 0)
        guard.hook(event('UserPromptSubmit'))
        guard.hook(event('Stop'))
        self.assertTrue(all(on for _, on in self.signals))
        self.assertEqual(self.state()['manualUntil'], 1000)
        guard.control('pause')
        guard.control('grace-30')
        self.assertFalse(self.signals[-1][1])
        self.assertEqual(self.state()['manualUntil'], 1000)

    @unittest.skipUnless(hasattr(guard.select, 'kqueue'), 'macOS deadline notifications')
    def test_shortened_wait_wakes_single_sleeping_worker(self):
        script = self.root / 'worker.py'
        marker = "if __name__ == '__main__':"
        source = Path(guard.__file__).read_text()
        self.assertEqual(source.count(marker), 1)
        script.write_text(source.replace(marker, """
ROOT = SERVICE = Path(__file__).parent
lid_closed = lambda: True
send = lambda enabled: True
time.time = lambda: time.clock_gettime(time.CLOCK_MONOTONIC)
""" + marker))
        # macOS Python 3.9 starts monotonic() at a different epoch per process.
        # The deadline shared with the worker must use the same system clock.
        def clock():
            return guard.time.clock_gettime(guard.time.CLOCK_MONOTONIC)

        self.now = clock()
        deadline = self.now + 2
        with guard.locked() as state:
            state['until'] = deadline - 60 + guard.GRACE
        with subprocess.Popen(['/usr/bin/python3', '-IB', str(script), 'worker']) as child:
            try:
                while not self.state().get('worker') and clock() < deadline:
                    guard.time.sleep(0.01)
                self.assertEqual(self.state().get('worker'), child.pid)
                self.now = clock()
                self.assertLess(self.now, deadline)
                guard.control('grace-1')
                self.assertAlmostEqual(self.state()['until'], deadline, places=4)
                self.assertEqual(child.wait(timeout=4), 0)
            finally:
                if child.poll() is None:
                    child.terminate()
        self.assertNotIn('worker', self.state())
        self.assertEqual(self.state()['last_signal'], 'off')
        self.assertAlmostEqual(self.state()['last_sent'], deadline, delta=0.5)

    def test_restore_only_valid_unpaused_timer_without_extending(self):
        for until, paused, expected in [(0, False, False), (100, False, False),
                                        (101, False, True), (-1, False, True),
                                        (200, True, False), (-1, True, False)]:
            with self.subTest(until=until, paused=paused):
                with guard.locked() as state:
                    state.update(manualUntil=until, paused=paused,
                                 active={'job': {'pid': None, 'turn': 'ongoing'}})
                before = self.state()
                guard.ensure_worker.reset_mock()
                self.assertTrue(guard.control('restore-manual'))
                self.assertEqual(guard.ensure_worker.call_count, int(expected))
                self.assertEqual(self.state(), before)
                self.assertFalse(self.signals)

    def test_hook_settings_message(self):
        for locale, expected in [('ko_KR', '확인해'), ('ja_JP.UTF-8', '確認して'), ('zh_CN', '设置'),
                                 ('zh_TW.UTF-8', '設定'), ('zh_HK', '設定'), ('zh-Hans-HK', '设置'),
                                 ('en_US', 'Check'), ('C', 'Check')]:
            self.assertIn(expected, guard.settings_message(locale))

    def test_standalone_cli(self):
        # Redirect the child before running any CLI command, including hooks.
        script = self.root / 'hook.py'
        marker = "if __name__ == '__main__':"
        source = Path(guard.__file__).read_text()
        self.assertEqual(source.count(marker), 1)
        script.write_text(source.replace(marker, """
ROOT = SERVICE = Path(__file__).parent
lid_closed = lambda: True
ensure_worker = lambda: None
send = lambda enabled: True
owner = lambda provider: None
""" + marker))

        def run(*args, payload=None):
            return subprocess.check_output(['/usr/bin/python3', '-IB', str(script), *args],
                                           text=True, input=json.dumps(payload), timeout=5)

        self.assertEqual(json.loads(run('status'))['grace_seconds'], 1200)
        run('grace-5')
        self.assertEqual(json.loads(run('status'))['grace_seconds'], 300)
        run('grace-0')
        self.assertEqual(json.loads(run('status'))['grace_seconds'], 0)
        for args, payload in [((), event('UserPromptSubmit')),
                              (('provider-claude',), event('UserPromptSubmit')),
                              (('provider-gemini',), event('BeforeAgent')),
                              (('provider-antigravity',), antigravity('PreInvocation'))]:
            self.assertEqual(json.loads(run(*args, payload=payload)), {})
        self.assertEqual(len(self.state()['active']), 4)
        run('manual-unlimited')
        run('restore-manual')
        run('disable-claude')
        self.assertEqual(self.state()['manualUntil'], -1)
        self.assertEqual(len(self.state()['active']), 3)
        run('manual-stop')
        self.assertEqual(self.state()['last_signal'], 'on')
        for idle, expected in [(False, 3), (True, 2)]:
            payload = dict(antigravity('Stop'), fullyIdle=idle)
            self.assertEqual(json.loads(run('provider-antigravity', payload=payload)),
                             {'decision': 'stop'})
            self.assertEqual(len(self.state()['active']), expected)


if __name__ == '__main__':
    unittest.main()
