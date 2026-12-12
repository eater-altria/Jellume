import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, call, patch

import run_android_test
from run_playback_window_test import window_server
from surface_frame_sampler import SurfaceFrameSampler


class ReportTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.output = self.root / 'latest.json'
        self.output.write_text('{"previous": true}')
        tools = self.root / 'build-tools/36'
        tools.mkdir(parents=True)
        (tools / 'aapt2').touch()
        (self.root / 'build').mkdir()
        (self.root / 'build/integration_response_data.json').write_text('{"stale": true}')

    def drive(self, target, report=None):
        def run(command, **kwargs):
            if command[1] == 'drive' and report is not None:
                directory = Path(kwargs['env']['FLUTTER_TEST_OUTPUTS_DIR'])
                (directory / 'integration_response_data.json').write_text(json.dumps(report))

        argv = ['runner', 'fixture', '--mode', 'debug', '--output', str(self.output),
                '--target', 'integration_test/' + target]
        self.addCleanup(os.chdir, os.getcwd())
        with patch.object(sys, 'argv', argv), patch.object(
            run_android_test, '__file__', str(self.root / 'tool/runner.py')
        ), patch.dict(os.environ, ANDROID_HOME=str(self.root)), patch(
            'shutil.which', return_value='flutter'
        ), patch('subprocess.run', side_effect=run), patch(
            'subprocess.check_output', return_value="package: name='app.altriayu.jellume.performance'"
        ):
            run_android_test.main()

    def test_missing_report_fails_even_with_old_files(self):
        for target in ('performance_suite_test.dart', 'browsing_performance_test.dart',
                       'app_performance_test.dart', 'sheet_performance_test.dart',
                       'scroll_performance_test.dart'):
            with self.subTest(target=target), self.assertRaisesRegex(RuntimeError, 'Missing'):
                self.drive(target)
        self.assertEqual(json.loads(self.output.read_text()), {'previous': True})

    def test_empty_report_fails(self):
        with self.assertRaisesRegex(RuntimeError, 'Empty'):
            self.drive('performance_suite_test.dart', {})

    def test_current_report_copied(self):
        self.drive('performance_suite_test.dart', {'frames': 12})
        self.assertEqual(json.loads(self.output.read_text()), {'frames': 12})

    def test_non_performance_target_can_omit_report(self):
        self.drive('night_mode_test.dart')
        self.assertEqual(json.loads(self.output.read_text()), {'previous': True})


class SamplerTests(unittest.TestCase):
    def test_poll_failure_belongs_only_to_its_segment(self):
        sampler = SurfaceFrameSampler('adb', 'fixture', Path('unused'))
        layer = 'SurfaceView[app.altriayu.jellume.performance/Main] (BLAST)'
        with patch('subprocess.check_output', return_value=layer), patch(
            'threading.Thread'
        ) as thread, patch.object(sampler, 'save'), patch.object(
            sampler, 'read', side_effect=[{1}, RuntimeError('timeout'), {2}, {3}, {4}]
        ):
            thread.return_value.is_alive.return_value = False
            sampler.marker('BEGIN', 'first')
            with patch.object(sampler.stop, 'wait', return_value=False):
                sampler.poll()
            sampler.marker('END', 'first')
            sampler.marker('BEGIN', 'second')
            sampler.marker('END', 'second')
        self.assertEqual(sampler.segments['first']['error'], 'timeout')
        self.assertIsNone(sampler.segments['second']['error'])
        self.assertEqual(sampler.segments['second']['present_ns'], [4])


class WindowServerTests(unittest.TestCase):
    bind = call('reverse', '--no-rebind', 'tcp:5278', 'tcp:5278')

    def test_existing_reverse_is_never_removed(self):
        adb = Mock(side_effect=subprocess.CalledProcessError(1, 'adb'))
        with patch('run_playback_window_test.ThreadingHTTPServer') as server:
            with self.assertRaises(subprocess.CalledProcessError), window_server(adb, None):
                self.fail('driver started despite mapping conflict')
            server.return_value.__exit__.assert_called_once()
        self.assertEqual(adb.mock_calls, [self.bind])

    def test_owned_reverse_removed_after_failure(self):
        adb = Mock()
        with patch('run_playback_window_test.ThreadingHTTPServer'), patch('threading.Thread'):
            with self.assertRaisesRegex(RuntimeError, 'driver'), window_server(adb, None):
                raise RuntimeError('driver')
        self.assertEqual(adb.mock_calls, [self.bind, call('reverse', '--remove', 'tcp:5278')])
