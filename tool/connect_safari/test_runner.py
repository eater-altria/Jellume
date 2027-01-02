"""Test the simulator and redirect guards without launching Xcode or a browser."""

import io
import json
from pathlib import Path
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, call, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import connect_safari_check as check


class SafariChecks(unittest.TestCase):
    def setUp(self):
        forbidden = patch.object(check.camera, 'output', side_effect=AssertionError('SDK access'))
        forbidden.start()
        self.addCleanup(forbidden.stop)

    def test_requires_exact_ios_simulator(self):
        ident = '11111111-2222-3333-4444-555555555555'
        expected = 'Jellume-Connect-Duo'
        for platform, name, state, device in [
            ('iOS', 'Other', 'Booted', ident),
            ('iOS', expected, 'Shutdown', ident),
            ('tvOS', expected, 'Booted', ident),
            ('iOS', expected, 'Booted', '11111111-2222-3333-4444-000000000000'),
        ]:
            data = {'devices': {'sim.' + platform + '-27-1': [
                {'udid': device, 'name': name, 'state': state},
            ]}}
            with self.subTest(name=name, platform=platform, state=state), \
                    patch.object(Path, 'read_text', return_value=ident), \
                    patch.object(check.camera, 'output', return_value=json.dumps(data)):
                with self.assertRaises(RuntimeError):
                    check.simulator('duo-sim', expected, 'iOS')

    def test_only_own_interface_and_expected_qr_shape(self):
        sample = b'http://192.168.40.5:34123/connect#' + b'A' * 43 + b'\n'
        with patch.object(check.camera, 'output', return_value='inet 192.168.40.5 netmask 0xffffff00'):
            self.assertEqual(check.validate_link(sample), sample.decode().strip())
            for source, change in [(b'.5:', b'.8:'), (b'192.168.40.5', b'127.0.0.1'),
                                   (b'34123', b'5277'), (b'connect#', b'connect?key='),
                                   (b'connect#', b'connect/../connect#'), (b'AAA', b'A\r\n')]:
                with self.subTest(replacement=change), self.assertRaises(RuntimeError):
                    check.validate_link(sample.replace(source, change))

    def test_local_tab_is_bound_to_one_android_tv_endpoint_and_no_other_location(self):
        address, guest, port = '10.0.2.15', '44001', b'33235\n'
        sample = b'http://10.0.2.15:44001/connect#' + b'Z' * 43 + b'\n'
        self.assertEqual(check.local_avd_link(sample, address, guest, port),
                         'http://127.0.0.1:33235/connect#' + 'Z' * 43)
        for bad in [sample.replace(b'.15:', b'.16:'), sample.replace(b'44001', b'44002'),
                    sample.replace(b'connect#', b'connect?key='), sample + b'\n',
                    sample.replace(b'ZZ', b'Z#'), sample[:-2] + b'\n']:
            with self.assertRaises(RuntimeError):
                check.local_avd_link(bad, address, guest, port)
        for bad in (b'80\n', b'70077\n', b'33235/\n', b'33235\n\n', b''):
            with self.assertRaises(RuntimeError):
                check.local_avd_link(sample, address, guest, bad)

    def test_redirect_is_local_one_time_and_not_cached(self):
        handler = SimpleNamespace(
            path='/issue20', server=SimpleNamespace(server_port=34455, target='synthetic-only'),
            headers={'Host': 'not-local:34455', 'User-Agent': 'iPhone'},
            send_error=Mock(), send_response=Mock(), send_header=Mock(), end_headers=Mock())
        check.Redirect.do_GET(handler)
        handler.send_error.assert_called_once_with(404)
        handler.send_header.assert_not_called()
        handler.headers['Host'] = '127.0.0.1:34455'
        check.Redirect.do_GET(handler)
        self.assertIsNone(handler.server.target)
        handler.send_header.assert_any_call('Cache-Control', 'no-store')
        handler.send_header.assert_any_call('Referrer-Policy', 'no-referrer')
        handler.send_header.assert_any_call('Location', 'synthetic-only')
        check.Redirect.do_GET(handler)
        handler.send_response.assert_called_once_with(302)
        self.assertEqual(handler.send_error.call_count, 2)

    def test_single_submission_requires_both_safari_and_tv(self):
        for action in ('button', 'return'):
            with self.subTest(action=action), patch.object(check, 'step'):
                ipc, ui = Mock(), Mock()
                events = io.BytesIO(action.encode('ascii') + b'\naction-sent\nclosed\nreleased\n')
                check.check_submission(ipc, io.BytesIO(b'passed\n'), ui, events, action)
                ipc.sendall.assert_called_once_with(b'released\n')
                self.assertEqual(ui.sendall.call_args_list, [call(b'submit\n'), call(b'finish\n')])

    def test_failed_submission_never_retries_or_acknowledges_release(self):
        for messages, tv in [
            (b'button-unavailable\n', b''),
            (b'draft-lost\n', b''),
            (b'return\naction-sent\nclosed\nreleased\n', b'passed\n'),
            (b'button\naction-sent\nopen-keyboard\n', b'passed\n'),
            (b'button\naction-sent\nopen-no-keyboard\n', b''),
            (b'button\naction-sent\nclosed\nno-disconnect\n', b'passed\n'),
            (b'button\naction-sent\nclosed\nreopened\n', b'passed\n'),
            (b'button\naction-sent\nreleased\n', b'passed\n'),
            (b'button\naction-sent\nclosed\nreleased\n', b''),
        ]:
            with self.subTest(events=messages), patch.object(check, 'step'):
                ipc, ui = Mock(), Mock()
                with self.assertRaises(RuntimeError):
                    check.check_submission(ipc, io.BytesIO(tv), ui, io.BytesIO(messages), 'button')
                ipc.sendall.assert_not_called()
                self.assertEqual(ui.sendall.call_args_list.count(call(b'submit\n')), 1)


if __name__ == '__main__':
    unittest.main()
