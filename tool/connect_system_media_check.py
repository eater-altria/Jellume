"""Run python3 tool/connect_system_media_check.py with the dedicated phone AVD booted.

Uses the isolated debug runner. No media server, permissions, notification
drawer, audio output, system-wide media keys or other app controls are needed.
"""

import argparse
import contextlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import signal
import socket
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
SERIAL = 'emulator-5562'
AVD = 'Jellume_Connect_Phone'
PACKAGE = 'app.altriayu.jellume.performance'
TAG = 'Jellume Connect'
TEST = 'integration_test/connect_system_media_test.dart'
OUTPUT = ROOT / '.tmp' / 'connect-system-media.json'
LOG = ROOT / '.tmp' / 'connect-system-media-driver.log'


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def android_sdk():
    sdk = os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT')
    if not sdk:
        properties = ROOT / 'android' / 'local.properties'
        if properties.is_file():
            sdk = next((line[8:] for line in properties.read_text().splitlines()
                        if line.startswith('sdk.dir=')), None)
    require(sdk, 'Configure the Android SDK first')
    root = Path(sdk).resolve()
    require((root / 'platform-tools' / 'adb').is_file(), 'Android platform-tools missing')
    return root


class Phone:
    def __init__(self, sdk):
        self.adb = sdk / 'platform-tools' / 'adb'
        self.pid = None

    def run(self, *args, data=None):
        # All outputs are private to the checker, including error paths.
        result = subprocess.run(
            [self.adb, '-s', SERIAL, *args], text=True, errors='replace',
            input=data, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=8,
        )
        require(result.returncode == 0, 'Dedicated emulator command failed')
        return result.stdout.strip()

    def verify(self, *, process=False):
        require(self.run('get-state') == 'device' and
                self.run('get-serialno') == SERIAL, 'Unexpected emulator serial')
        require(self.run('shell', 'getprop', 'ro.kernel.qemu') == '1',
                'Refusing to run outside an emulator')
        name = self.run('emu', 'avd', 'name').splitlines()
        require(name and name[0] == AVD, 'Unexpected AVD')
        require(self.run('shell', 'getprop', 'sys.boot_completed') == '1',
                'Wait for the phone emulator to finish booting')
        if process:
            require(self.pid and self.run('shell', 'pidof', PACKAGE) == self.pid,
                    'Unexpected test package process')

    @contextlib.contextmanager
    def reverse(self, port):
        self.verify()
        endpoint = f'tcp:{port}'
        self.run('reverse', '--no-rebind', endpoint, endpoint)
        try:
            yield
        finally:
            self.verify()
            mappings = self.run('reverse', '--list').splitlines()
            if any(row.split()[-2:] == [endpoint, endpoint] for row in mappings):
                self.run('reverse', '--remove', endpoint)

    def active(self):
        # Filter on the AVD. The monitor identifies sessions only by tag, so
        # two sessions with that tag must fail closed regardless of ordering.
        listing = self.run(
            'shell', "cmd media_session list-sessions | "
            "sed -n '/^Sessions:/p; /^[[:space:]]*tag=Jellume Connect, package=/p'",
        ).splitlines()
        require(listing and listing[0] == 'Sessions:', 'Cannot enumerate session tags')
        targets = [line.strip() for line in listing[1:]]
        require(all(line == f'tag={TAG}, package={PACKAGE}' for line in targets),
                'Ambiguous media session tag')
        return len(targets)

    def record(self):
        # AOSP dumps one package/tag header followed by the owner, state,
        # volume, metadata and queue. Never forward the system session dump.
        return self.run(
            'shell', "dumpsys media_session | sed -n "
            r"'/^[[:space:]]*Jellume Connect app[.]altriayu[.]jellume[.]performance\/Jellume Connect\//,"
            r"/^[[:space:]]*queueTitle=/p'",
        )

    def matches(self, expected):
        count = self.active()
        record = self.record()
        if expected is None:
            return count == 0 and not record
        if count != 1 or not record:
            return False
        fields = [line.strip() for line in record.splitlines()]
        if (fields.count('package=' + PACKAGE) != 1 or 'active=true' not in fields or
                not any(line.startswith(f'ownerPid={self.pid},') for line in fields)):
            return False
        episode, playing, position = expected
        title = f'Fixture {episode} {self.pid}'
        if not any(line.startswith('metadata:') and title in line and
                   'Fixture TV' in line and 'Loopback' in line for line in fields):
            return False
        if not any('volumeType=REMOTE' in line and 'controlType=FIXED' in line
                   for line in fields):
            return False
        state = next((line for line in fields if line.startswith('state=PlaybackState')), '')
        code = 3 if playing else 2
        status = re.search(r'\bstate=(?:[A-Z_]+\()?(\d+)\)?,', state)
        speed = re.search(r'\bspeed=([0-9.]+),', state)
        mask = re.search(r'\bactions=(\d+),', state)
        if not (status and int(status[1]) == code and speed and
                float(speed[1]) == (1.25 if playing else 0) and
                f', position={position},' in state and mask):
            return False
        # PlaybackState play, pause, play/pause, seek and one adjacent item.
        actions = int(mask[1])
        controls = 4 | 2 | 512 | 256
        return actions & controls == controls and actions & (16 | 32) == (
            32 if episode == 'A' else 16
        )

    def check(self, expected, stage):
        deadline = time.monotonic() + 9
        while time.monotonic() < deadline:
            if self.matches(expected):
                if expected is not None:
                    return
                # Also catch accidental re-publication after a queued update.
                time.sleep(.3)
                if self.matches(None):
                    return
            time.sleep(.12)
        raise RuntimeError(f'Unexpected Android media state during {stage}')

    def button(self, command, expected):
        require(command in ('play', 'pause', 'next', 'previous') and expected,
                'Invalid controller operation')
        self.verify(process=True)
        self.check(expected, f'before {command}')
        require(self.active() == 1, 'Session changed before command')
        # monitor sends to a named MediaController. Never use global dispatch.
        output = self.run(
            'shell', '-T', "cmd media_session monitor 'Jellume Connect'",
            data=command + '\nq\n',
        )
        require('Monitoring session ' + TAG in output and
                'Failed to dispatch' not in output, 'Target controller unavailable')


def drive(phone, sock, nonce):
    sock.settimeout(40)
    with sock.makefile('rb') as source:
        hello = re.fullmatch(rb'hello ([0-9a-f]{32}) ([1-9][0-9]{0,8})\n',
                             source.readline(96))
        require(hello and hmac.compare_digest(hello[1], nonce.encode()),
                'Unexpected test connection')
        phone.pid = hello[2].decode()
        phone.verify(process=True)
        sock.sendall(b'ok hello\n')
        first = ('A', True, 11000)
        resumed = ('A', True, 17000)
        stages = [
            ('idle', None), ('published', first),
            ('pause', ('A', False, 11000)), ('play', first),
            ('next', ('B', True, 23000)), ('previous', first),
            ('native-local', None), ('dart-local', None), ('restored', resumed),
            ('ended', None), ('restarted', resumed), ('disconnected', None),
            ('done', None),
        ]
        previous = None
        results = []
        for stage, expected in stages:
            require(source.readline(64) == (stage + '\n').encode(),
                    f'Driver did not reach {stage}')
            if stage in ('pause', 'play', 'next', 'previous'):
                phone.button(stage, previous)
            else:
                phone.verify(process=True)
            phone.check(expected, stage)
            previous = expected
            results.append(stage)
            print(f'Android MediaSession verified: {stage}', flush=True)
            sock.sendall(f'ok {stage}\n'.encode())
        return results


def run():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', choices=[SERIAL], default=SERIAL)
    parser.parse_args()
    sdk = android_sdk()
    phone = Phone(sdk)
    phone.verify()
    nonce = secrets.token_hex(16)
    OUTPUT.parent.mkdir(exist_ok=True)
    with socket.socket() as server, tempfile.TemporaryDirectory() as temp:
        server.bind(('127.0.0.1', 0))
        server.listen(1)
        server.settimeout(.5)
        port = server.getsockname()[1]
        report = Path(temp) / 'result.json'
        with phone.reverse(port), LOG.open('w') as log:
            command = [
                sys.executable, 'tool/run_android_test.py', SERIAL,
                '--target', TEST, '--mode', 'debug', '--output', str(report),
                '--define', f'CONNECT_MEDIA_PORT={port}',
                '--define', f'CONNECT_MEDIA_NONCE={nonce}',
            ]
            process = subprocess.Popen(
                command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                env={**os.environ, 'ANDROID_HOME': str(sdk)}, start_new_session=True,
            )
            try:
                deadline = time.monotonic() + 720
                while True:
                    require(process.poll() is None, 'Isolated runner exited before setup')
                    require(time.monotonic() < deadline, 'Isolated build timed out')
                    try:
                        connection, _ = server.accept()
                        break
                    except socket.timeout:
                        pass
                with connection:
                    results = drive(phone, connection, nonce)
                require(process.wait(timeout=90) == 0, 'Flutter assertions failed')
            finally:
                if process.poll() is None:
                    # Closing IPC lets Dart run its teardown and the isolated
                    # runner stop the verified package, even on assertion failure.
                    try:
                        process.wait(timeout=45)
                    except subprocess.TimeoutExpired:
                        os.killpg(process.pid, signal.SIGTERM)
                        try:
                            process.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            os.killpg(process.pid, signal.SIGKILL)
                            process.wait()
                        if phone.pid:
                            phone.verify(process=True)
                            phone.run('shell', 'am', 'force-stop', PACKAGE)
        summary = {'avd': AVD, 'serial': SERIAL, 'package': PACKAGE, 'steps': results,
                   'transport': 'loopback', 'syntheticTv': True}
        if report.exists():
            dart = json.loads(report.read_text()).get('connect_system_media')
            if dart is not None:
                require(dart.get('commands') == ['playback.setPlaying', 'playback.setPlaying',
                                                'playback.next', 'playback.previous'],
                        'Unexpected WebSocket callback order')
                summary['commands'] = dart['commands']
        OUTPUT.write_text(json.dumps(summary, indent=2) + '\n')
        print(f'Android media checks passed. Report saved to {OUTPUT.relative_to(ROOT)}')


if __name__ == '__main__':
    try:
        run()
    except RuntimeError as error:
        sys.exit(f'{error}. See {LOG.relative_to(ROOT)} for isolated runner output.')
    except (OSError, ValueError, subprocess.SubprocessError):
        sys.exit(f'Emulator or IPC failure. See {LOG.relative_to(ROOT)}.')
