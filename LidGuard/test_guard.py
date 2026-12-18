import concurrent.futures
import json
import os
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch
import codex_awake as a


def event(action, chat='first', turn='1'):
    return dict(hook_event_name=action, session_id=chat, turn_id=turn,
                prompt='do not copy me', last_assistant_message='never save this')


class TestTimer(unittest.TestCase):
    def setUp(self):
        self.state = {}
        lid = patch.object(a, 'lid_closed', return_value=True)
        lid.start()
        self.addCleanup(lid.stop)

    def at(self, t, action=None, chat='first', turn='1'):
        return a.update(self.state, t, event(action, chat, turn) if action else None, os.getpid())

    def test_exact_boundary(self):
        self.assertEqual(self.at(1, 'UserPromptSubmit'), 60)
        for t in range(6000, 80000, 6000):
            self.at(t, 'PostToolUse')
        self.assertEqual(self.at(80000), 60)
        self.at(80001, 'Stop')
        self.assertEqual(self.state['until'], 81201)
        self.assertEqual(self.at(81200), 1)
        self.assertEqual(self.at(81201), 0)

    def test_last_chat_only(self):
        self.at(1, 'UserPromptSubmit')
        self.at(10, 'UserPromptSubmit', 'second')
        self.at(20, 'Stop')
        self.assertEqual(self.at(2000), 60)
        self.assertEqual(self.state['until'], 0)
        self.at(2200, 'Stop', 'second')
        self.assertEqual(self.state['until'], 3400)

    def test_new_prompt_cancels_grace(self):
        self.at(0, 'UserPromptSubmit')
        self.at(70, 'Stop')
        self.at(1269, 'UserPromptSubmit', turn='2')
        self.assertEqual(self.at(1270), 60)
        self.at(1400, 'Stop', turn='2')
        self.assertEqual(self.state['until'], 2600)
        self.assertEqual(self.at(2600), 0)

    def test_interrupted_and_archived(self):
        self.at(1, 'UserPromptSubmit')
        self.at(2, 'Interrupt')
        self.assertEqual(self.state['until'], 1202)
        self.at(100, 'SessionEnd')
        self.assertEqual(self.state['until'], 1202)
        self.at(140, 'UserPromptSubmit', turn='3')
        self.at(260, 'SessionEnd', turn=None)
        self.assertEqual(self.state['until'], 1460)

    def test_late_stop_and_duplicate_stop(self):
        self.at(1, 'UserPromptSubmit')
        self.at(20, 'UserPromptSubmit', turn='2')
        self.at(21, 'Stop', turn='1')
        self.assertEqual(self.state['until'], 0)
        self.at(30, 'Stop', turn='2')
        self.at(80, 'Stop', turn='2')
        self.assertEqual(self.state['until'], 1230)

    def test_no_task_on_unknown_stop(self):
        self.assertEqual(self.at(1, 'Stop'), 0)
        self.assertEqual(self.at(3, 'SessionEnd'), 0)

    def test_lost_process(self):
        self.at(1, 'UserPromptSubmit')
        with patch.object(a, 'live', return_value=False):
            self.at(55)
        self.assertEqual(self.state['until'], 1255)
        self.assertEqual(self.at(1255), 0)


class TestRuntime(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        for p in [patch.object(a, 'ROOT', Path(tmp.name)), patch.object(a, 'owner', return_value=os.getpid()),
                  patch.object(a, 'SERVICE', Path(tmp.name)), patch.object(a, 'ensure_worker'),
                  patch.object(a, 'lid_closed', return_value=True)]:
            p.start()
            self.addCleanup(p.stop)

    def test_never_signal_legacy(self):
        with patch.object(a.subprocess, "run") as run:
            self.assertFalse(a.send(True))
            run.assert_not_called()

    def test_order_matches_menu(self):
        entries = {'2':{'turn':'one'},'3':{'turn':'three'},'20':{'turn':'two'}}
        self.assertEqual(a.work_token(entries), 'f06c4d15eb9ff6fa0867ac388b92d441')

    def test_recover_missing_stop(self):
        a.hook(event('UserPromptSubmit'))
        with a.locked() as s:
            token = a.work_token(s['active'])
        a.finish_confirmed(token, 250)
        with a.locked() as s:
            self.assertEqual((s['active'],s['until']), ({},1450))
        a.hook(event('UserPromptSubmit', turn='next'))
        with a.locked() as s:
            self.assertEqual(s['until'], 0)

    def test_new_work_during_confirmation_is_kept(self):
        a.hook(event('UserPromptSubmit'))
        with a.locked() as s:
            token = a.work_token(s['active'])
        a.hook(event('UserPromptSubmit', turn='next'))
        with self.assertRaisesRegex(RuntimeError, 'Work changed'):
            a.finish_confirmed(token, 100)
        with a.locked() as s:
            self.assertEqual(s['active'][a.key('first')]['turn'], a.key('next'))
            self.assertEqual(s['until'], 0)

    def test_concurrent_hooks_no_payload(self):
        def run(item):
            a.hook(event(*item))
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            list(pool.map(run, [('UserPromptSubmit', str(i)) for i in range(20)]))
            list(pool.map(run, [('Stop', str(i)) for i in range(19)]))
        raw = (a.ROOT / 'state.json').read_text()
        self.assertNotIn('do not copy me', raw)
        self.assertNotIn('never save this', raw)
        self.assertEqual(len(json.loads(raw)['active']), 1)
        self.assertEqual(json.loads(raw)['until'], 0)
        a.hook(event('Stop','19'))
        self.assertAlmostEqual(json.loads((a.ROOT/'state.json').read_text())['until'], time.time()+1200, delta=2)

    def test_worker_clock(self):
        t = [500.0]
        signals = []
        def sleep(delay):
            t[0] += delay
            if t[0] == 560:
                a.hook(event('Stop'))
            if t[0] == 1700:
                a.hook(event('UserPromptSubmit', turn='2'))
            if t[0] == 1820:
                a.hook(event('Stop', turn='2'))
        def send(enabled):
            signals.append((t[0], enabled))
            self.assertLess(len(signals), 60)
            return True
        # Waiting for ps can call time.sleep and advance the simulated clock
        # past a scheduled event. Keep this task's process identity fixed.
        with patch.object(a, 'processes', return_value={os.getpid(): 'test-owner'}), \
             patch.object(a.time, 'time', side_effect=lambda: t[0]), \
             patch.object(a.time, 'sleep', side_effect=sleep), patch.object(a, 'send', side_effect=send):
            a.hook(event('UserPromptSubmit'))
            a.worker()
        self.assertEqual([t for t,on in signals if not on], [3020])
        self.assertIn((1760, True), signals)
        self.assertEqual(signals[0], (500, True))

    def test_signal_scope(self):
        fifo = a.SERVICE / 'request'
        os.mkfifo(fifo)
        self.assertFalse(a.send(True))
        fd = os.open(fifo, os.O_RDONLY | os.O_NONBLOCK)
        try:
            fifo.chmod(0o222)
            self.assertFalse(a.send(True))
            fifo.chmod(0o200)
            with patch.object(a.os, 'getuid', return_value=os.getuid()+1):
                self.assertFalse(a.send(True))
            self.assertTrue(a.send(True))
            self.assertTrue(a.send(False))
            self.assertEqual(os.read(fd, 64), b'10')
        finally:
            os.close(fd)

    def test_wrong_file(self):
        path = a.SERVICE / 'request'
        path.write_text('unchanged')
        self.assertFalse(a.send(True))
        self.assertEqual(path.read_text(), 'unchanged')

    def test_symlink(self):
        path = a.SERVICE / 'request'
        link = a.SERVICE / 'target'
        link.write_text('original')
        path.symlink_to(link)
        self.assertFalse(a.send(False))
        self.assertEqual(link.read_text(), 'original')

    def test_heartbeat_expiry(self):
        f = a.SERVICE / 'status'
        self.assertEqual(a.service_status(), 'unavailable')
        f.write_text('active %d' % int(time.time()))
        self.assertEqual(a.service_status(), 'active')
        f.write_text('active %d' % (int(time.time()) - 60))
        self.assertEqual(a.service_status(), 'stale')

    def test_user_pause(self):
        a.hook(event('UserPromptSubmit'))
        with a.locked() as state:
            state['paused'] = True
        sent = []
        def tick(delay):
            a.hook(event('Stop'))
            with a.locked() as state:
                state['until'] = 0
        with patch.object(a.time,'sleep',side_effect=tick), patch.object(a,'send',side_effect=lambda on: sent.append(on) or True):
            a.worker()
        self.assertEqual(sent, [False, False])

if __name__ == '__main__':
    unittest.main()
