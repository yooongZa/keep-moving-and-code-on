"""No clock sleeps, live configuration, or power requests."""
import json
import unittest
from unittest.mock import patch
import codex_awake as a


def message(tool, action, number, turn='turn'):
    event = dict(prompt='private prompt', tool_input='some command', tool_response='output secret')
    if tool == 'antigravity':
        event.update(hookEventName=action, conversationId='chat' + str(number))
    else:
        event.update(hook_event_name=action, session_id='chat' + str(number))
        if tool == 'codex':
            event['turn_id'] = turn
        elif tool == 'claude':
            event['prompt_id'] = turn
    return event


class Deadlines(unittest.TestCase):
    def setUp(self):
        ids = patch.object(a, 'processes', return_value={42: 'original'})
        self.ids = ids.start()
        self.addCleanup(ids.stop)
        live = patch.object(a, 'live', return_value=True)
        live.start()
        self.addCleanup(live.stop)

    def tick(self, now, action=None, chat=0, turn='turn', closed=True):
        event = message(self.tool, action, chat, turn) if action else None
        return a.update(self.state, now, event, self.pid, self.tool, closed=closed)

    def begin(self, tool, count=7, pid=42):
        self.state = {}
        self.tool = tool
        self.pid = pid
        for n in range(count):
            self.tick(100, a.PROVIDER_EVENTS[tool][0], n)
        self.assertEqual(len(self.state['active']), count)
        self.assertEqual(self.state['checks'][tool], 'started')

    def test_seven_missing_stops_and_long_sleep(self):
        for tool in a.PROVIDER_EVENTS:
            for pid in [42, None]:
                with self.subTest(tool=tool, pid=pid):
                    self.begin(tool, pid=pid)
                    self.assertEqual(self.tick(7299), 1)
                    self.assertEqual(self.tick(7300), 60)
                    self.assertEqual(self.state['until'], 8500)
                    self.assertFalse(self.state['active'])
                    self.assertEqual(self.tick(8500), 0)
                    self.begin(tool, pid=pid)
                    self.assertEqual(self.tick(86500), 0)
                    self.assertFalse(self.state['until'])
                    self.assertNotEqual(self.state['checks'][tool], 'verified')

    def test_matching_activity_only(self):
        for tool in ('codex', 'claude'):
            self.begin(tool)
            self.tick(7100, 'PreToolUse')
            self.tick(7200, 'PostToolUse', 1, 'late')
            self.tick(7250, 'PreToolUse', 1, None)
            self.tick(7300)
            self.assertEqual(len(self.state['active']), 1)
            self.assertEqual(self.state['until'], 0)
            for stamp in range(14000, 90000, 7000):
                self.tick(stamp, 'PostToolUse')
                self.assertEqual(len(self.state['active']), 1)
            self.tick(91000, 'Stop')
            self.assertEqual(self.state['checks'][tool], 'verified')
            self.tick(91001, 'PostToolUse')
            self.tick(91002, 'Stop')
            self.assertEqual(self.state['until'], 92200)
            self.assertFalse(self.state['active'])
            for word in ('private prompt', 'some command', 'output secret', 'chat0'):
                self.assertNotIn(word, json.dumps(self.state))

    def test_status_requires_both_events(self):
        for tool in a.PROVIDER_EVENTS:
            self.begin(tool, 1)
            end = 'AfterAgent' if tool == 'gemini' else 'Stop'
            self.tick(120, end, 99)
            self.assertEqual(self.state['checks'][tool], 'started')
            self.tick(140, end)
            self.assertEqual(self.state['checks'][tool], 'verified')
            self.assertFalse(self.state['active'])

    def test_reuse_and_expiry_do_not_confirm_detection(self):
        self.begin('codex', 1)
        self.ids.return_value = {42: 'reused'}
        self.tick(200, 'PostToolUse')
        self.assertFalse(self.state['active'])
        self.assertEqual(self.state['until'], 1400)
        self.tick(210, 'Stop')
        self.assertEqual(self.state['checks']['codex'], 'started')
        self.tick(300, 'UserPromptSubmit', turn='next')
        self.tick(301, 'SessionEnd', turn='turn')
        self.assertEqual(len(self.state['active']), 1)
        self.assertEqual(self.state['until'], 0)

    def test_legacy_deadline_survives_restart(self):
        self.tool, self.pid = 'codex', None
        self.state = {'active': {'old': {'turn': 'id'}}, 'graceMinutes': 5}
        self.tick(100)
        self.state = json.loads(json.dumps(self.state))
        self.tick(4000)
        self.assertEqual(self.state['active']['old']['expires'], 7300)
        self.tick(7460)
        self.assertEqual(self.state['until'], 7600)
        self.assertEqual(self.tick(7461, closed=False), 0)
        self.assertEqual(self.tick(7462), 0)

    def test_manual_and_pause_at_boundary(self):
        self.begin('codex', 1)
        self.state.update(manualUntil=10000, paused=True)
        self.tick(7300, 'UserPromptSubmit', turn='next')
        self.assertEqual(self.state['until'], 0)
        self.tick(7400, 'Stop', turn='next')
        self.assertFalse(a.wants_lease(self.state, self.tick(9000), True))
        self.state['paused'] = False
        self.assertTrue(a.wants_lease(self.state, self.tick(9001), True))
        self.assertEqual(self.tick(10000), 0)

    def test_no_resurrection_from_background_stop(self):
        for tool in ('antigravity', 'claude'):
            self.begin(tool, 1)
            background = dict(message(tool, 'Stop', 0), background_tasks=[{}], fullyIdle=False)
            a.update(self.state, 7300, background, self.pid, tool, closed=True)
            self.assertFalse(self.state['active'])
            self.assertEqual(self.state['until'], 8500)


if __name__ == '__main__':
    unittest.main()
