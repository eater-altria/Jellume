#!/usr/bin/env python3
"""Run night-mode native checks on a dedicated iOS simulator, restoring appearance."""
import argparse
import os
import shutil
import subprocess
import sys


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True, help='Dedicated iOS simulator UDID')
    parser.add_argument('--flutter', default=shutil.which('flutter') or 'flutter')
    args = parser.parse_args()
    os.chdir(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

    def appearance(*values):
        return subprocess.check_output(
            ['xcrun', 'simctl', 'ui', args.device, 'appearance', *values], text=True
        ).strip()

    previous = appearance()
    try:
        appearance('light')
        process = subprocess.Popen([
            args.flutter, 'drive', '--driver=test_driver/integration_test.dart',
            '--target=integration_test/night_mode_native_test.dart', '-d', args.device,
        ], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
        try:
            for line in process.stdout:
                print(line, end='', flush=True)
                if 'NIGHT_MODE_REQUEST_DARK' in line:
                    appearance('dark')
                elif 'NIGHT_MODE_REQUEST_LIGHT' in line:
                    appearance('light')
            return process.wait()
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait()
    finally:
        if previous in ('dark', 'light'):
            appearance(previous)


if __name__ == '__main__':
    sys.exit(main())
