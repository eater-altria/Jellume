import contextlib
import io
from pathlib import Path
import socket
import subprocess
import unittest
from unittest.mock import Mock, call, patch

import connect_camera_check as check


class TestCameraRunner(unittest.TestCase):
    def setUp(self):
        # None of these tests may invoke an SDK, emulator, or adb.
        blocked = patch.object(check, 'output', side_effect=AssertionError('unexpected external command'))
        blocked.start()
        self.addCleanup(blocked.stop)

    def test_unrelated_targets_and_invalid_combinations_are_refused(self):
        invalid = [
            ['--tv-android', 'emulator-5562', '--browser', 'chrome'],
            ['--tv-android', check.TV_SERIAL, '--android', check.SERIAL, '--apk', 'x'],
            ['--tv-android', check.TV_SERIAL, '--device', 'x', '--browser', 'webkit'],
            ['--device', 'x', '--android', check.SERIAL, '--apk', 'x', '--search-only'],
            ['--device', 'x', '--browser', 'webkit', '--apk', 'x'],
            ['--device', 'x', '--browser', 'webkit', '--play-on-tv'],
            ['--tv-android', check.TV_SERIAL, '--browser', 'chrome', '--play-on-tv'],
            ['--device', 'x', '--android', check.SERIAL, '--apk', 'x',
             '--search-only', '--play-on-tv'],
        ]
        for options in invalid:
            with self.subTest(options=options), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit):
                    check.arguments(options)

    def test_tv_simulator_flags_stay_separate_from_the_phone_route(self):
        for search in ([], ['--search-only']):
            args = check.arguments(['--device', 'test-udid', '--browser', 'webkit', *search])
            command = check.tv_command(args, 45132, Path('tmp'))
            self.assertEqual(command[1].name, 'tvos_simulator.py')
            self.assertIn('--dart-define=CAMERA_BROWSER=true', command)
            self.assertIn('--dart-define=CAMERA_SEARCH_ONLY=' + str(bool(search)).lower(), command)
            self.assertNotIn('--dart-define=CAMERA_PLAY_ON_TV=true', command)
        args = check.arguments(['--device', 'test-udid', '--android', check.SERIAL, '--apk', 'x'])
        command = check.tv_command(args, 45132, Path('tmp'))
        self.assertIn('--dart-define=CAMERA_BROWSER=false', command)
        self.assertIn('--dart-define=CAMERA_SEARCH_ONLY=false', command)
        self.assertNotIn('--dart-define=CAMERA_PLAY_ON_TV=true', command)

    def test_phone_playback_requires_its_isolated_entry_and_explicit_flag(self):
        args = check.arguments(['--device', 'test-udid', '--android', check.SERIAL,
                                '--apk', 'x', '--play-on-tv'])
        command = check.tv_command(args, 45132, Path('tmp'))
        self.assertIn('--dart-define=CAMERA_PLAY_ON_TV=true', command)
        self.assertIn('--dart-define=CAMERA_BROWSER=false', command)
        normal = b'package:jellume/main.dart'
        fixture = normal + check.PHONE_TARGET.encode() + b'CONNECT_CAMERA_PHONE'
        check.check_kernel(normal, False)
        check.check_kernel(fixture, True)
        for value, play in [(fixture, False), (normal, True),
                            (normal + b'integration_test/another_test.dart', True),
                            (fixture + b'package:integration_test/integration_test.dart', True)]:
            with self.assertRaises(RuntimeError):
                check.check_kernel(value, play)

    def test_only_the_dedicated_phone_can_use_the_playback_fixture(self):
        correct = ['device', check.SERIAL, '1', check.AVD + '\nOK', '1', '36', 'emulator']
        for i, value in enumerate(['offline', check.TV_SERIAL, '0', check.TV_AVD, '0', '35', 'tv']):
            wrong = correct.copy()
            wrong[i] = value
            with self.subTest(check=i), patch.object(check, 'adb', side_effect=wrong):
                with self.assertRaises(RuntimeError):
                    check.verify_phone()
        with patch.object(check, 'adb', side_effect=correct):
            check.verify_phone()

    def test_phone_cleanup_only_removes_its_own_reverse(self):
        for to in [5277, 5522]:
            mapping = f'host-x tcp:5277 tcp:{to}'
            with self.subTest(to=to), patch.object(check, 'verify_phone') as verify, patch.object(
                check, 'adb', side_effect=['', '', mapping, '']
            ) as adb:
                with self.assertRaises(TimeoutError), check.reverse(5277, phone=True):
                    raise TimeoutError()
                self.assertEqual(verify.call_count, 2)
                self.assertIn(call('reverse', '--no-rebind', 'tcp:5277', 'tcp:5277'), adb.mock_calls)
                self.assertEqual(call('reverse', '--remove', 'tcp:5277') in adb.mock_calls, to == 5277)
            with patch.object(check, 'verify_phone'), patch.object(check, 'adb', return_value=mapping) as adb:
                with self.assertRaises(RuntimeError), check.reverse(5277, phone=True):
                    self.fail('pre-existing mapping was not refused')
                self.assertEqual(adb.mock_calls, [call('reverse', '--list')])

    def test_ui_chooses_the_bottom_tab_and_checks_the_player_tools(self):
        ui = ('<hierarchy>'
              '<node package="other" content-desc="Now playing" bounds="[0,995][10,999]"/>'
              f'<node package="{check.PACKAGE}" text="Now playing" bounds="[0,1][48,49]"/>'
              f'<node package="{check.PACKAGE}" text="Now playing" bounds="[100,750][160,790]"/>'
              f'<node package="{check.PACKAGE}" content-desc="Speed" bounds="[200,600][250,650]"/>'
              f'<node package="{check.PACKAGE}" content-desc="Pause" bounds="[100,500][150,550]"/>'
              '</hierarchy>')
        with patch.object(check, 'adb', return_value=ui) as adb, patch.object(check, 'step'):
            check.locate('Now playing', lowest=True)
            self.assertEqual(adb.mock_calls[-1], call('shell', 'input', 'tap', '130', '770'))
            check.locate('Pause', guard=('Speed',))
            self.assertEqual(adb.mock_calls[-1], call('shell', 'input', 'tap', '125', '525'))
            check.locate('Speed', observe=True)
            self.assertEqual(adb.mock_calls[-1], call('shell', '-tt', 'uiautomator', 'dump', '/dev/tty'))

    def test_content_taps_scroll_clear_of_both_system_buttons_and_pinned_header(self):
        def ui(y):
            return ('<hierarchy>'
                    f'<node package="{check.PACKAGE}" bounds="[0,0][720,1280]">'
                    f'<node package="{check.PACKAGE}" text="fixture" bounds="[45,{y}][425,{y + 90}]"/>'
                    '</node></hierarchy>')
        for y in (82, 1170):
            log = io.StringIO()
            responses = [ui(y), '', ui(590), '']
            with self.subTest(y=y), patch.object(check, 'adb', side_effect=responses) as adb, \
                    patch.object(check.time, 'sleep'), patch.object(check, 'step'), \
                    contextlib.redirect_stdout(log):
                check.locate('fixture', scroll='up', content=True)
                self.assertEqual(adb.mock_calls[1].args[:3], ('shell', 'input', 'swipe'))
                self.assertEqual(int(adb.mock_calls[1].args[4]) > int(adb.mock_calls[1].args[6]),
                                 y > 600)
                self.assertEqual(adb.mock_calls[-1], call('shell', 'input', 'tap', '235', '635'))
                self.assertNotIn('fixture', log.getvalue())
                self.assertIn('bounds=(45, 590, 425, 680)', log.getvalue())

    def test_content_under_navigation_is_never_tapped_if_scroll_is_blocked(self):
        ui = ('<hierarchy>'
              f'<node package="{check.PACKAGE}" bounds="[0,0][720,1280]">'
              f'<node package="{check.PACKAGE}" text="row" bounds="[40,1180][400,1270]"/>'
              '</node></hierarchy>')
        with patch.object(check, 'adb', return_value=ui) as adb, patch.object(check.time, 'sleep'), \
                contextlib.redirect_stdout(io.StringIO()), self.assertRaises(RuntimeError):
            try:
                check.locate('row', scroll='up', content=True)
            finally:
                self.assertFalse(any('tap' in x.args for x in adb.mock_calls))

    def test_playback_waits_for_each_tv_observation_and_process_exit(self):
        ipc = Mock()
        events = io.BytesIO(b'playing\npaused\nresumed\npaused\nresumed\nindependent\n')
        with patch.object(check, 'verify_phone'), patch.object(check, 'pause_phone') as pause, \
                patch.object(check, 'locate', return_value=('351', '751')) as locate, \
                patch.object(check, 'step'), patch.object(
                    check, 'adb', side_effect=['421', '', '421', '', subprocess.CalledProcessError(1, 'pidof')]
                ) as adb:
            check.play_from_phone(ipc, events)
            self.assertEqual([v.args[0] for v in locate.call_args_list], [
                'Minimize', 'A Journey Beyond', 'Play on · This device', 'Play on Fixture TV',
                'Play from the start on TV', 'Play on · This device', 'Jellume Connect is connected',
                'Now playing', 'Play', 'Play',
            ])
            self.assertEqual(pause.mock_calls, [call('421'), call('421', ('351', '751'))])
            self.assertEqual(adb.mock_calls[-2:], [
                call('shell', 'am', 'force-stop', check.PACKAGE),
                call('shell', 'pidof', check.PACKAGE),
            ])
            ipc.sendall.assert_called_once_with(b'stopped\n')
            self.assertEqual(events.read(), b'')

    def test_playback_never_stops_a_replaced_app_or_acknowledges_early(self):
        for events in [b'playing\npaused\nresumed\n', b'playing\nresumed\n',
                       b'playing\npaused\nresumed\npaused\nresumed\n']:
            ipc = Mock()
            with patch.object(check, 'verify_phone'), patch.object(check, 'locate'), patch.object(check, 'pause_phone'), \
                    patch.object(check, 'step'), patch.object(check, 'adb', side_effect=['421', '', '422']) as adb:
                with self.assertRaises(RuntimeError):
                    check.play_from_phone(ipc, io.BytesIO(events))
                self.assertNotIn(call('shell', 'am', 'force-stop', check.PACKAGE), adb.mock_calls)
                ipc.sendall.assert_not_called()

    def test_pause_requires_the_isolated_phone_player_and_checks_foreground_for_taps(self):
        with patch.object(check, 'Phone') as phone_class, patch.object(check, 'adb') as adb:
            phone = phone_class.return_value
            phone.active.return_value = 1
            metadata = ('ownerPid=421, active=true volumeType=REMOTE\n'
                        'metadata: 星际漫游, Fixture TV\nstate=PlaybackState {state=PLAYING(3),')
            for change in ('421', 'Fixture TV', '星际漫游', 'REMOTE', '(3)'):
                phone.record.return_value = metadata.replace(change, '')
                with self.subTest(field=change), patch.object(check.time, 'monotonic', side_effect=[0, 9]), \
                        self.assertRaises(RuntimeError):
                    check.pause_phone('421')
                phone.run.assert_not_called()
                adb.assert_not_called()
            phone.record.return_value = metadata
            phone.run.return_value = 'Monitoring session Jellume Connect'
            check.pause_phone('421')
            phone.run.assert_called_once_with('shell', '-T', "cmd media_session monitor 'Jellume Connect'",
                                              data='pause\nq\n')
            phone.run.return_value = 'mCurrentFocus=other/activity'
            with self.assertRaises(RuntimeError):
                check.pause_phone('421', ('321', '765'))
            adb.assert_not_called()
            phone.run.return_value = 'mCurrentFocus=' + check.PACKAGE + '/activity'
            check.pause_phone('421', ('321', '765'))
            adb.assert_called_once_with('shell', 'input', 'tap', '321', '765')

    def test_android_tv_uses_the_isolated_debug_driver(self):
        args = check.arguments(['--tv-android', check.TV_SERIAL, '--browser', 'chrome',
                                '--search-only'])
        command = check.tv_command(args, 45132, Path('tmp'))
        self.assertEqual(command[1].name, 'run_android_test.py')
        self.assertEqual(command[2:7], [
            'emulator-5560', '--mode', 'debug', '--target',
            'integration_test/connect_camera_host_test.dart',
        ])
        self.assertIn('--define=CAMERA_SIM=Jellume_Connect_TV', command)
        self.assertIn('--define=CAMERA_SEARCH_ONLY=true', command)
        self.assertIn('--define=CAMERA_PORT=45132', command)

    def test_forward_is_removed_even_if_the_browser_fails(self):
        interface = '3: wlan0    inet 10.0.2.16/24 brd 10.0.2.255 scope global wlan0'
        control, fixture = socket.socketpair()
        with control, fixture, patch.object(check, 'verify_tv'), patch.object(
            check, 'tv_adb', side_effect=['1234', interface, '50001', '']
        ) as adb:
            fixture.sendall(b'avd 10.0.2.16 48931\n')
            fixture.settimeout(1)
            with self.assertRaises(TimeoutError), check.avd_browser(control) as route:
                self.assertEqual(route, ['--avd', '10.0.2.16', '48931', '50001'])
                self.assertEqual(fixture.recv(6), b'ready\n')
                raise TimeoutError()
            self.assertEqual(adb.mock_calls[-2:], [
                call('forward', '--no-rebind', 'tcp:0', 'tcp:48931'),
                call('forward', '--remove', 'tcp:50001'),
            ])

    def test_forward_is_never_opened_on_any_other_interface(self):
        for address, port in [('127.0.0.1', 45132), ('10.0.2.19', 45132),
                              ('10.0.2.16', 5277), ('10.0.2.16', 99999)]:
            control, fixture = socket.socketpair()
            with self.subTest(address=address, port=port), control, fixture, patch.object(
                check, 'verify_tv'
            ), patch.object(
                check, 'tv_adb', side_effect=['1234', '3: wlan0    inet 10.0.2.16/24']
            ) as adb:
                fixture.sendall(f'avd {address} {port}\n'.encode())
                with self.assertRaises(RuntimeError), check.avd_browser(control):
                    self.fail('unexpected forwarding')
                self.assertTrue(all(c.args[0] != 'forward' for c in adb.mock_calls))

    def test_dedicated_avd_and_tv_feature_are_required(self):
        checks = ['device', '1', check.TV_AVD + '\nOK', '1', 'true']
        for index, value in enumerate(['offline', '0', check.AVD, '0', 'false']):
            responses = checks.copy()
            responses[index] = value
            with self.subTest(index=index), patch.object(check, 'tv_adb', side_effect=responses):
                with self.assertRaises(RuntimeError):
                    check.verify_tv()
        with patch.object(check, 'tv_adb', side_effect=checks):
            check.verify_tv()

    def test_foreign_reverse_is_never_changed(self):
        for dest in ('tcp:5277', 'tcp:5278'):
            with self.subTest(dest=dest), patch.object(
                check, 'tv_adb', return_value='host-x tcp:5277 ' + dest
            ) as adb:
                if dest == 'tcp:5277':
                    with check.reverse(5277, reuse=True):
                        pass
                else:
                    with self.assertRaises(RuntimeError), check.reverse(5277, reuse=True):
                        self.fail('conflicting reverse reused')
                self.assertEqual(adb.mock_calls, [call('reverse', '--list')])

    def test_only_owned_reverse_is_removed_on_driver_failure(self):
        for retained in (False, True):
            binding = 'host-x tcp:48231 tcp:' + ('48232' if retained else '48231')
            with self.subTest(retained=retained), patch.object(check, 'verify_tv'), patch.object(
                check, 'tv_adb', side_effect=['', '', binding, '']
            ) as adb:
                with self.assertRaises(TimeoutError), check.reverse(48231):
                    raise TimeoutError()
                expected = [
                    call('reverse', '--list'),
                    call('reverse', '--no-rebind', 'tcp:48231', 'tcp:48231'),
                    call('reverse', '--list'),
                ]
                if not retained:
                    expected.append(call('reverse', '--remove', 'tcp:48231'))
                self.assertEqual(adb.mock_calls, expected)


if __name__ == '__main__':
    unittest.main()
