"""Offline guards for the dedicated Chrome AVD runner. No SDK or devices required."""

import contextlib
import io
from pathlib import Path
import subprocess
import unittest
from unittest.mock import MagicMock, Mock, call, patch

import connect_android_chrome_check as check


UUID = '00000000-0000-4000-9000-000000000000'
IDENTITY = ['device', 'emulator-5564', '1', 'Jellume_Connect_Chrome\nOK', '1', '36']
CHROME = ['package:/system/Play.apk', 'package:/system/Chrome.apk', '1234']


class AndroidChromeRunnerTests(unittest.TestCase):
    def setUp(self):
        for target in ('output', 'child'):
            guard = patch.object(check, target, side_effect=AssertionError('unexpected external command'))
            guard.start()
            self.addCleanup(guard.stop)

    def test_only_the_dedicated_tv_and_browser_can_be_selected(self):
        good = ['--device', UUID, '--android', 'emulator-5564']
        args = check.arguments(good)
        self.assertFalse(args.content_shell)
        self.assertTrue(check.arguments(good + ['--content-shell']).content_shell)
        command = check.camera.tv_command(args, 41223, Path('tmp'))
        self.assertEqual(command[1].name, 'tvos_simulator.py')
        self.assertIn('--dart-define=CAMERA_SIM=' + UUID, command)
        self.assertIn('--dart-define=CAMERA_BROWSER=true', command)
        self.assertIn('--dart-define=CAMERA_SEARCH_ONLY=true', command)
        self.assertNotIn('--dart-define=CAMERA_PLAY_ON_TV=true', command)
        for bad in [good[:2], good[:-1] + ['emulator-5562'], good[:-1] + ['emulator-5560'],
                    good + ['--apk', 'app.apk'], good + ['--play-on-tv'], good + ['--preflight'],
                    ['--device', 'booted', '--android', check.SERIAL]]:
            with self.subTest(args=bad), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                check.arguments(bad)

    def test_shell_preflight_never_starts_chrome_or_the_tv(self):
        argv = ['check', '--preflight', '--android', check.SERIAL, '--content-shell']
        replies = IDENTITY + CHROME + ['43212'] + IDENTITY + ['']
        with patch.object(check, 'child') as child, patch.object(check, 'step'), \
                patch.object(check.os, 'umask'), patch.object(check.sys, 'argv', argv), \
                patch.object(check, 'adb', side_effect=replies) as adb:
            child.return_value.__enter__.return_value.wait.return_value = 0
            check.main()
            child.assert_called_once()
            self.assertEqual(child.call_args.args[0],
                             ['node', check.DRIVER, '43212', '--content-shell', '--preflight'])
            self.assertNotIn(call('shell', 'pidof', check.PACKAGE), adb.mock_calls)
            self.assertIn(call('shell', 'pidof', 'org.chromium.content_shell_apk'), adb.mock_calls)
            self.assertEqual([c for c in adb.mock_calls if c.args[0] == 'forward'], [
                call('forward', '--no-rebind', 'tcp:0', 'localabstract:content_shell_devtools_remote'),
                call('forward', '--remove', 'tcp:43212'),
            ])

    def test_wrong_identity_or_browser_refused_before_forward(self):
        for i, wrong in enumerate(['offline', 'emulator-5562', '0', 'Jellume_Connect_TV',
                                   '0', '35', '', '', '']):
            replies = IDENTITY + CHROME
            replies[i] = wrong
            with self.subTest(step=i), patch.object(check, 'output', side_effect=replies) as output:
                with self.assertRaises(RuntimeError), check.chrome_forward():
                    self.fail('unverified target was accepted')
                self.assertEqual(output.call_count, i + 1)
                for invocation in output.call_args_list:
                    self.assertEqual(invocation.args[:3],
                                     (check.SDK / 'platform-tools/adb', '-s', 'emulator-5564'))
                    self.assertNotIn('forward', invocation.args)

    def test_cleanup_only_removes_the_allocated_port_even_if_chrome_quits(self):
        for failure in [None, TimeoutError, KeyboardInterrupt]:
            replies = IDENTITY + CHROME + ['43212'] + IDENTITY + ['']
            guard = self.assertRaises(failure) if failure else contextlib.nullcontext()
            with self.subTest(failure=failure), patch.object(check, 'adb', side_effect=replies) as adb:
                with guard, check.chrome_forward() as port:
                    self.assertEqual(port, '43212')
                    if failure:
                        raise failure()
                self.assertEqual([c for c in adb.mock_calls if c.args[:1] == ('forward',)], [
                    call('forward', '--no-rebind', 'tcp:0', 'localabstract:chrome_devtools_remote'),
                    call('forward', '--remove', 'tcp:43212'),
                ])

    def test_cleanup_cannot_touch_a_replacement_target(self):
        replies = IDENTITY + CHROME + ['43212'] + IDENTITY[:3] + ['another-avd']
        with patch.object(check, 'adb', side_effect=replies) as adb:
            with self.assertRaises(RuntimeError), check.chrome_forward():
                pass
            self.assertEqual(adb.mock_calls[-1], call('emu', 'avd', 'name'))

    def test_failures_do_not_print_the_qr_or_read_the_ipc_socket(self):
        ipc = Mock()
        with patch.object(check, 'child') as child, patch.object(check, 'step') as step, \
                patch.dict(check.os.environ, DEBUG='pw:*', PWDEBUG='1', NODE_DEBUG='http'):
            child.return_value.__enter__.return_value.wait.return_value = 9
            with self.assertRaises(RuntimeError):
                check.browser('43212', Path('tmp'), ipc)
            step.assert_called_once_with('Android Chrome checkpoint 9')
            self.assertEqual(child.call_args.args[0], ['node', check.DRIVER, '43212'])
            options = child.call_args.kwargs
            self.assertIs(options['stdin'], ipc)
            self.assertIs(options['stdout'], ipc)
            self.assertFalse({'DEBUG', 'PWDEBUG', 'NODE_DEBUG'} & set(options['env']))
            self.assertEqual(ipc.mock_calls, [])
            child.return_value.__enter__.return_value.wait.return_value = 0
            check.browser('43212', Path('tmp'))
            self.assertEqual(child.call_args.args[0][-1], '--preflight')
            self.assertEqual(child.call_args.kwargs['stdout'], subprocess.DEVNULL)

    def test_tv_driver_failure_cannot_be_reported_as_browser_success(self):
        args = check.arguments(['--device', UUID, '--android', check.SERIAL])
        ipc = MagicMock()
        with patch.object(check, 'child') as child, patch.object(check, 'step'), \
                patch.object(check, 'adb', side_effect=IDENTITY + CHROME + ['43212'] + IDENTITY + ['']), \
                patch.object(check.socket, 'socket') as sock, patch.object(check, 'browser') as browser:
            tv = child.return_value.__enter__.return_value
            tv.poll.return_value = None
            tv.wait.return_value = 1
            listener = sock.return_value.__enter__.return_value
            listener.getsockname.return_value = ('127.0.0.1', 43213)
            listener.accept.return_value = (ipc, ('127.0.0.1', 43214))
            with self.assertRaises(RuntimeError):
                check.run(args, Path('tmp'))
            listener.bind.assert_called_once_with(('127.0.0.1', 0))
            browser.assert_called_once_with('43212', Path('tmp'), ipc, content_shell=False)
            self.assertIn('--dart-define=CAMERA_PORT=43213', child.call_args.args[0])
            self.assertNotIn('43212', child.call_args.args[0])
            tv.wait.assert_called_once_with(timeout=90)


if __name__ == '__main__':
    unittest.main()
