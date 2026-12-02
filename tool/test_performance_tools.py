import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from surface_frame_sampler import SurfaceFrameSampler


class PresentationTests(unittest.TestCase):
    def test_uses_actual_present_not_desired_or_ready_and_ignores_pending(self):
        sampler = SurfaceFrameSampler('adb', 'fixture', Path('unused.json'))
        sampler.layer = 'fixture SurfaceView (BLAST)'
        latency = '8333333\n10 200 50\n11 200 51\n20 0 60\n30 9223372036854775807 70\n40 300 80\n'
        with patch('surface_frame_sampler.subprocess.check_output', return_value=latency):
            self.assertEqual(sampler.read(), {200, 300})

    def test_report_excludes_command_wait_but_keeps_a_real_stall(self):
        with tempfile.TemporaryDirectory() as directory:
            report = Path(directory) / 'frames.json'
            report.write_text(json.dumps({
                'library_scroll/0': {
                    'present_ns': [x * 1000000 for x in [10, 20, 100, 108, 132, 140, 300]],
                    'native_input_ns': {'DOWN': 100000000, 'UP': 140000000},
                    'error': None,
                },
            }))
            result = subprocess.check_output([
                sys.executable, str(Path(__file__).with_name('performance_report.py')), str(report),
            ], text=True)
            # Four in-gesture presents, including the real 24 ms missed frame.
            self.assertIn('library_scroll | 1 | 4 | 75.00 | 75.00 | 24.00 | 24.00', result)

    def test_missing_present_data_is_not_a_successful_fps_result(self):
        with tempfile.TemporaryDirectory() as directory:
            report = Path(directory) / 'frames.json'
            report.write_text(json.dumps({'settings_scroll/0': {'present_ns': [], 'error': None}}))
            result = subprocess.check_output([
                sys.executable, str(Path(__file__).with_name('performance_report.py')), str(report),
            ], text=True)
            self.assertIn('INVALID presentation sample', result)
            self.assertNotIn('Actual SurfaceView presents:', result)

    def test_sheet_report_uses_only_presents_during_the_route(self):
        with tempfile.TemporaryDirectory() as directory:
            report = Path(directory) / 'frames.json'
            report.write_text(json.dumps({'open/0': {
                'present_ns': [t * 1000000 for t in [10, 50, 100, 110, 130, 200, 260]],
                'route_window_ns': [100000000, 130000000],
            }}))
            result = subprocess.check_output([
                sys.executable, str(Path(__file__).with_name('performance_report.py')), str(report),
            ], text=True)
            self.assertIn('open | 1 | 3 | 66.67 | 66.67 | 20.00 | 20.00', result)

    def test_unsupported_native_touch_log_cannot_report_a_passing_fps(self):
        with tempfile.TemporaryDirectory() as directory:
            report = Path(directory) / 'frames.json'
            report.write_text(json.dumps({'settings_scroll/0': {
                'present_ns': [100000000, 108000000, 116000000],
                'native_input': True, 'native_input_ns': {}, 'error': None,
            }}))
            result = subprocess.check_output([
                sys.executable, str(Path(__file__).with_name('performance_report.py')), str(report),
            ], text=True)
            self.assertIn('native touch boundaries unavailable', result)
            self.assertNotIn('Actual SurfaceView presents:', result)


if __name__ == '__main__':
    unittest.main()
