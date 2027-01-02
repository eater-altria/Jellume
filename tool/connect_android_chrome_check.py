"""Run the tvOS search fixture against Chrome or Chromium ContentShell in a dedicated AVD.

python3 tool/connect_android_chrome_check.py --device UUID --android emulator-5564
python3 tool/connect_android_chrome_check.py --device UUID --android emulator-5564 --content-shell
python3 tool/connect_android_chrome_check.py --preflight --android emulator-5564 --content-shell

Start the synthetic server and the tvOS simulator first. Boot the dedicated API
36 Google Play Jellume_Connect_Chrome AVD on port 5564 with Chrome open, ready
and signed out, or explicitly select Chromium ContentShell with only about:blank
open. Preflight needs no TV or server. This script never installs an image,
starts a browser, accepts terms, changes settings, or takes a QR argument.
"""

import argparse
import contextlib
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import sys
import tempfile
import time

import connect_camera_check as camera
from connect_camera_check import ROOT, SDK, child, output, require, step


SERIAL = 'emulator-5564'
AVD = 'Jellume_Connect_Chrome'
PACKAGE = 'com.android.chrome'
SHELL_PACKAGE = 'org.chromium.content_shell_apk'
DRIVER = ROOT / 'test/support/connect_android_chrome.mjs'


def arguments(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--device', help='Booted tvOS simulator UUID')
    mode.add_argument('--preflight', action='store_true', help='Check the Android browser only')
    parser.add_argument('--android', required=True, choices=[SERIAL])
    parser.add_argument('--content-shell', action='store_true',
                        help='Use the Chromium test shell instead of Google Chrome')
    args = parser.parse_args(argv)
    if args.preflight:
        return args
    if not re.fullmatch(r'[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}', args.device):
        parser.error('Expected a tvOS simulator UUID')
    target = camera.arguments(['--device', args.device.upper(), '--browser', 'chrome', '--search-only'])
    target.content_shell = args.content_shell
    target.preflight = False
    return target


def adb(*args):
    # Use the constant even after the command line has been validated.
    return output(SDK / 'platform-tools/adb', '-s', SERIAL, *args)


def verify_avd():
    require(adb('get-state') == 'device')
    require(adb('get-serialno') == SERIAL)
    require(adb('shell', 'getprop', 'ro.kernel.qemu') == '1')
    require(adb('emu', 'avd', 'name').splitlines()[:1] == [AVD])
    require(adb('shell', 'getprop', 'sys.boot_completed') == '1')
    require(adb('shell', 'getprop', 'ro.build.version.sdk') == '36')


def verify_chrome(content_shell=False):
    expected = SHELL_PACKAGE if content_shell else PACKAGE
    for package in ('com.android.vending', expected):
        require(adb('shell', 'pm', 'path', package).startswith('package:/'))
    require(re.fullmatch(r'[1-9][0-9]*', adb('shell', 'pidof', expected)))


@contextlib.contextmanager
def chrome_forward(content_shell=False):
    verify_avd()
    verify_chrome(content_shell)
    endpoint = 'content_shell_devtools_remote' if content_shell else 'chrome_devtools_remote'
    port = adb('forward', '--no-rebind', 'tcp:0', 'localabstract:' + endpoint)
    require(re.fullmatch('[1-9][0-9]{3,4}', port) and 1024 < int(port) <= 65535)
    try:
        yield port
    finally:
        # Browser shutdown must not prevent removing our ephemeral mapping.
        verify_avd()
        adb('forward', '--remove', 'tcp:' + port)


def browser(port, directory, ipc=None, *, content_shell=False):
    command = ['node', DRIVER, port]
    if content_shell:
        command.append('--content-shell')
    if ipc is None:
        command.append('--preflight')
    # Keep protocol traces away from the QR socket and any debug log sinks.
    env = {k: v for k, v in os.environ.items() if k not in
           {'DEBUG', 'PWDEBUG', 'NODE_DEBUG', 'NODE_OPTIONS', 'DEBUG_FILE'}}
    stream = ipc if ipc is not None else subprocess.DEVNULL
    with child(command, directory, stdin=stream, stdout=stream, env=env) as web:
        status = web.wait(timeout=120 if ipc is not None else 30)
        if status:
            name = 'Chromium ContentShell' if content_shell else 'Android Chrome'
            step(f'{name} checkpoint {status}')
            raise RuntimeError()


def run(args, directory):
    with socket.socket() as listener:
        listener.bind(('127.0.0.1', 0))
        listener.listen(1)
        listener.settimeout(1)
        command = camera.tv_command(args, listener.getsockname()[1], directory)
        step('Waiting for tvOS search and the one-time QR')
        with child(command, directory, stdout=subprocess.DEVNULL) as tv:
            deadline = time.monotonic() + 600
            while True:
                require(tv.poll() is None and time.monotonic() < deadline)
                try:
                    ipc, _ = listener.accept()
                    break
                except socket.timeout:
                    continue
            listener.close()
            with ipc, chrome_forward(args.content_shell) as port:
                step('Checking browser pairing, composition, draft, Chinese search and release')
                # Only the TV fixture and the browser driver handle the QR.
                browser(port, directory, ipc, content_shell=args.content_shell)
            step('Waiting for the tvOS integration driver')
            require(tv.wait(timeout=90) == 0)


def main():
    args = arguments()
    os.umask(0o077)
    step('Verifying the dedicated API 36 Google Play emulator and test browser')
    with tempfile.TemporaryDirectory() as tmp:
        directory = Path(tmp)
        # Do not hold a debugging port open while the TV build is running.
        with chrome_forward(args.content_shell) as port:
            step('Checking Chromium ContentShell and its single blank tab' if args.content_shell else
                 'Checking the Android Chrome debugging endpoint and a disposable tab')
            browser(port, directory, content_shell=args.content_shell)
        if args.preflight:
            step('Browser preflight passed')
            return
        step('Verifying the booted tvOS simulator')
        listing = json.loads(output('xcrun', 'simctl', 'list', 'devices', 'available', '--json'))
        require(any(d['udid'] == args.device and d['state'] == 'Booted'
                    for runtime, devices in listing['devices'].items()
                    if '.tvOS-' in runtime for d in devices))
        run(args, directory)
    step('Passed')


if __name__ == '__main__':
    def stop(*_):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, stop)
    try:
        main()
    except (Exception, KeyboardInterrupt) as error:
        sys.exit(f'Failed during {camera.stage} ({type(error).__name__})')
