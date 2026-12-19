import json
import hashlib
import os
from pathlib import Path
import shlex
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import provider_config as p


class ProviderConfigTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name) / "user's home $(noop)"
        self.home.mkdir()

    def cli(self, *args, code=0):
        proc = subprocess.run([sys.executable, '-I', '-B', p.__file__, *args],
                              env={'HOME': str(self.home), 'PATH': '/usr/bin:/bin'},
                              capture_output=True, text=True, timeout=10)
        self.assertEqual(proc.returncode, code, proc.stdout + proc.stderr)
        self.assertEqual(proc.stderr, '')
        return json.loads(proc.stdout)

    def put(self, provider, content):
        path = self.home / p.PATHS[provider]
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content if isinstance(content, str) else json.dumps(content))
        return path

    def test_approved_311_codex_commands_survive_app_replacement(self):
        # Freeze the public hook definition independently of hook_group().
        # A different interpreter, argv, timeout or event would need review.
        resources = '/Applications/KEEP MOVING AND CODE ON.app/Contents/Resources'
        handler = {'type': 'command', 'timeout': 3, 'command':
                   f"exec '{resources}/Python/bin/python3' -IB '{resources}/Power/codex_awake.py'"}
        original = {'hooks': {event: [{'hooks': [handler]}] for event in
                              ('UserPromptSubmit', 'Stop', 'Interrupt', 'SessionEnd',
                               'PreToolUse', 'PostToolUse')}}
        before = json.dumps(original)
        with patch.object(sys, 'executable', resources + '/Python/bin/python3'), \
             patch.object(p, 'SCRIPT', Path(resources + '/Power/codex_awake.py')):
            for action in ('status', 'install'):
                self.assertEqual(p.edit(original, self.home, 'codex', action, None), ('ready', False))
        self.assertEqual(before, json.dumps(original))

    def test_real_cli_in_empty_home(self):
        missing = dict.fromkeys(p.PATHS, 'missing')
        ready = dict.fromkeys(p.PATHS, 'ready')
        self.assertEqual(self.cli('status'), missing)
        self.assertEqual(list(self.home.iterdir()), [])
        self.assertEqual(self.cli('install', '--only', *p.PATHS), ready)
        self.assertEqual(self.cli('status'), ready)
        expected = {
            'codex': {'UserPromptSubmit', 'Stop', 'Interrupt', 'SessionEnd', 'PreToolUse', 'PostToolUse'},
            'claude': {'UserPromptSubmit', 'Stop', 'StopFailure', 'SessionEnd', 'PreToolUse', 'PostToolUse'},
            'gemini': {'BeforeAgent', 'AfterAgent', 'SessionEnd'},
            'antigravity': {'PreInvocation', 'Stop'},
        }
        for provider, path in p.PATHS.items():
            target = self.home / path
            self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o600)
            config = json.loads(target.read_text())
            agy = provider == 'antigravity'
            hooks = config[p.NAME if agy else 'hooks']
            self.assertEqual(set(hooks), expected[provider])
            for entries in hooks.values():
                group, = entries
                handler = group if agy else group['hooks'][0]
                self.assertEqual(handler['type'], 'command')
                self.assertEqual(handler['timeout'], {'gemini': 5000, 'codex': 3}.get(provider, 5))
                args = [sys.executable, '-IB', str(p.SCRIPT)]
                self.assertEqual(shlex.split(handler['command']), ['exec'] + args if provider == 'codex'
                                 else args + ['provider-' + provider])
        self.assertEqual(self.cli('install', '--only', *p.PATHS), ready)
        self.assertEqual(list(self.home.rglob('*.bak')), [])
        self.assertEqual(self.cli('uninstall', '--only', *p.PATHS), missing)
        self.assertEqual(self.cli('uninstall', '--only', *p.PATHS), missing)
        self.assertEqual(len(list(self.home.rglob('*.bak'))), len(p.PATHS))
        for path in p.PATHS.values():
            self.assertEqual(json.loads((self.home / path).read_text()), {})

    def test_existing_settings_preserved_and_backed_up(self):
        other = {'hooks': [{'type': 'command', 'command': 'echo hi'}]}
        for provider in p.PATHS:
            with self.subTest(provider=provider):
                key = 'my-formatter' if provider == 'antigravity' else 'hooks'
                original = {key: {p.EVENTS[provider][0]: [other]}, 'other': {'token': '비공개'}}
                path = self.put(provider, original)
                before = path.read_bytes()
                self.assertEqual(p.configure(self.home, provider, 'install'), 'ready')
                backup, = path.parent.glob('*.bak')
                self.assertEqual(backup.read_bytes(), before)
                self.assertEqual(stat.S_IMODE(backup.stat().st_mode), 0o600)
                config = json.loads(path.read_text())
                config['other']['after'] = True
                self.put(provider, config)
                self.assertEqual(p.configure(self.home, provider, 'uninstall'), 'missing')
                original['other']['after'] = True
                self.assertEqual(json.loads(path.read_text()), original)

    def test_only_one_tool_and_version_gated_interrupt(self):
        self.assertEqual(self.cli('install', '--only', 'claude', '--claude-version', '2.1.195'),
                         {'claude': 'ready'})
        self.assertFalse((self.home / '.gemini').exists())
        self.assertFalse((self.home / '.codex').exists())
        path = self.home / p.PATHS['claude']
        self.assertNotIn('Interrupt', json.loads(path.read_text())['hooks'])
        args = ('--only', 'claude', '--claude-version', '2.1.335')
        self.assertEqual(self.cli('status', *args), {'claude': 'partial'})
        self.assertEqual(self.cli('install', *args), {'claude': 'ready'})
        self.assertIn('Interrupt', json.loads(path.read_text())['hooks'])
        self.assertEqual(self.cli('uninstall', '--only', 'claude'), {'claude': 'missing'})
        self.assertEqual(json.loads(path.read_text()), {})

    def test_disabled_hook_system_is_respected(self):
        for provider, cfg in [('claude', {'disableAllHooks': True}),
                              ('gemini', {'hooksConfig': {'enabled': False}}),
                              ('gemini', {'hooksConfig': {'disabled': [p.NAME]}}),
                              ('antigravity', {p.NAME: {'enabled': False}})]:
            path = self.put(provider, cfg)
            for action in ['status', 'install']:
                self.assertEqual(p.configure(self.home, provider, action), 'disabled')
            self.assertEqual(json.loads(path.read_text()), cfg)
        self.assertEqual(list(self.home.rglob('*.bak')), [])

    def test_reject_conflicts_without_dumping_values(self):
        for provider, raw in [('codex', {'hooks': {'Stop': [{'hooks': [
                                    {'command': 'exec my-custom/codex_awake.py'}]}]}}),
                              ('claude', '{"secret": "private", "secret": 2}'),
                              ('gemini', 'not json private'),
                              ('claude', {'hooks': {'Stop': 'private'}}),
                              ('antigravity', {p.NAME: {'Stop': [{'command': 'private'}]}}),
                              ('gemini', {'hooks': {'AfterAgent': [{'hooks': [{'name': p.NAME}]}]}})]:
            path = self.put(provider, raw)
            before = path.read_bytes()
            self.assertEqual(p.configure(self.home, provider, 'install'), 'conflict')
            self.assertEqual(path.read_bytes(), before)
        self.assertEqual(self.cli('install', '--only', *p.PATHS, code=1), dict.fromkeys(p.PATHS, 'conflict'))
        self.assertEqual(list(self.home.rglob('*.bak')), [])

    def test_missing_script_symlinks_hardlinks_and_read_only_settings(self):
        with patch.object(p, 'SCRIPT', self.home / 'missing.py'):
            self.assertEqual(p.configure(self.home, 'claude', 'install'), 'error')
        other = self.home / 'other'
        other.mkdir()
        (self.home / '.gemini').symlink_to(other)
        self.assertEqual(p.configure(self.home, 'antigravity', 'install'), 'error')
        self.assertFalse(list(other.iterdir()))
        target = other / 'source'
        target.write_text('{}')
        path = self.home / p.PATHS['claude']
        path.parent.mkdir()
        path.symlink_to(target)
        self.assertEqual(p.configure(self.home, 'claude', 'install'), 'error')
        path.unlink()
        os.link(target, path)
        self.assertEqual(p.configure(self.home, 'claude', 'install'), 'conflict')
        path.unlink()
        path.write_text('{}')
        path.chmod(0o400)
        self.assertEqual(p.configure(self.home, 'claude', 'install'), 'conflict')
        self.assertEqual(target.read_text(), '{}')
        self.assertEqual(path.read_text(), '{}')

    def test_do_not_replace_edits_made_during_install(self):
        path = self.put('gemini', {})
        save = p.save

        def changed(*args):
            path.write_text('{"changed":true}')
            save(*args)

        with patch.object(p, 'save', changed):
            self.assertEqual(p.configure(self.home, 'gemini', 'install'), 'conflict')
        self.assertEqual(path.read_text(), '{"changed":true}')
        self.assertFalse(list(self.home.rglob('*.tmp')))

    def test_codex_preference_and_duplicate_inline_hook(self):
        settings = self.home/'.codex/config.toml'
        settings.parent.mkdir()
        for text, expected in [('[features]\nhooks = false', 'disabled'),
                               ('[features]\ncodex_hooks = false', 'disabled'),
                               ('[[hooks.Stop]]\ncommand = "custom/codex_awake.py"', 'conflict')]:
            settings.write_text(text)
            self.assertEqual(p.configure(self.home, 'codex', 'install'), expected)
            self.assertEqual(settings.read_text(), text)
            self.assertFalse((self.home/p.PATHS['codex']).exists())

    def test_only_known_legacy_groups_are_migrated_with_backups(self):
        legacy = self.home/p.LEGACY
        legacy.parent.mkdir(parents=True)
        legacy.write_text('stand-in for 2.8')
        original = legacy.read_bytes()
        with patch.object(p, 'BUILD_17_SHA', hashlib.sha256(original).hexdigest()):
            for provider in p.PATHS:
                section = p.NAME if provider == 'antigravity' else 'hooks'
                group = p.hook_group(self.home, provider, legacy=True)
                config = {section: {event: [group] for event in p.EVENTS[provider]}, 'other': True}
                path = self.put(provider, config)
                before = path.read_bytes()
                self.assertEqual(p.configure(self.home, provider, 'status'), 'upgrade')
                legacy.write_text('customized')
                for operation in ('install', 'uninstall'):
                    self.assertEqual(p.configure(self.home, provider, operation), 'conflict')
                    self.assertEqual(path.read_bytes(), before)
                legacy.write_bytes(original)
                self.assertEqual(p.configure(self.home, provider, 'install'), 'ready')
                self.assertIn(before, [b.read_bytes() for b in path.parent.glob('.*.bak')])
                self.assertEqual(p.configure(self.home, provider, 'install'), 'ready')
                for entries in json.loads(path.read_bytes())[section].values():
                    self.assertEqual(entries, [p.hook_group(self.home, provider)])
                self.assertEqual(p.configure(self.home, provider, 'uninstall'), 'missing')
                self.assertEqual(json.loads(path.read_text()), {'other': True})
                self.assertEqual(legacy.read_bytes(), original)

    def test_cli_skips_writes_without_explicit_selection_and_rolls_back_partial_install(self):
        for action in ('install', 'uninstall'):
            proc = subprocess.run([sys.executable, '-IB', p.__file__, action],
                                  env={'HOME': str(self.home)}, capture_output=True, timeout=5)
            self.assertEqual(proc.returncode, 2)
            self.assertFalse(list(self.home.iterdir()))
        self.put('claude', {'disableAllHooks': True})
        self.assertEqual(self.cli('install', '--only', 'gemini', 'claude', code=1),
                         {'gemini': 'missing', 'claude': 'disabled'})
        self.assertFalse((self.home/p.PATHS['gemini']).exists())

    def test_shell_quoting_for_app_and_executable(self):
        runtime = str(self.home/'Python/bin/python3')
        bundle = self.home/'KEEP MOVING AND CODE ON.app/Contents/Resources/Power/codex_awake.py'
        with patch.object(p, 'SCRIPT', bundle), patch.object(p.sys, 'executable', runtime):
            group = p.hook_group(self.home, 'codex')
            self.assertEqual(shlex.split(group['hooks'][0]['command']), ['exec', runtime, '-IB', str(bundle)])
            group = p.hook_group(self.home, 'claude')
            self.assertEqual(shlex.split(group['hooks'][0]['command']),
                             [runtime, '-IB', str(bundle), 'provider-claude'])


if __name__ == '__main__':
    unittest.main()
