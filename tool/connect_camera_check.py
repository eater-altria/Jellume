"""Run after starting node tool/fixture_server.cjs and a dedicated TV simulator.

python3 tool/connect_camera_check.py --device UUID --android emulator-5562 --apk FILE
python3 tool/connect_camera_check.py --device UUID --android emulator-5562 --apk FIXTURE_APK --play-on-tv
python3 tool/connect_camera_check.py --device UUID --browser webkit
python3 tool/connect_camera_check.py --tv-android emulator-5560 --browser chrome --search-only
Chrome or Playwright WebKit must be installed for the corresponding web run.
Use an idle Jellume_Connect_Phone AVD and the performance debug lib/main.dart APK.
For --play-on-tv use the performance debug integration_test/support/connect_phone_fixture.dart
APK built with --dart-define=CONNECT_CAMERA_PHONE=true.
For Android TV, boot the Jellume_Connect_TV AVD on port 5560 before running.
Only browser runs accept --search-only.
"""

import argparse
import base64
import contextlib
import ipaddress
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET
import zipfile

from connect_system_media_check import Phone

ROOT = Path(__file__).resolve().parents[1]
AVD = 'Jellume_Connect_Phone'
SERIAL = 'emulator-5562'
PACKAGE = 'app.altriayu.jellume.performance'
TV_AVD = 'Jellume_Connect_TV'
TV_SERIAL = 'emulator-5560'
TV_TARGET = 'integration_test/connect_camera_host_test.dart'
PHONE_TARGET = 'integration_test/support/connect_phone_fixture.dart'
SDK = Path(os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT')
           or Path.home() / 'Library/Android/sdk')
stage = 'preflight'


def step(name):
    global stage
    stage = name
    print(name, flush=True)


def require(ok):
    if not ok:
        raise RuntimeError()


def output(*args, timeout=18):
    return subprocess.check_output(args, stderr=subprocess.DEVNULL, timeout=timeout,
                                   text=True, errors='replace').strip()


def adb(*args, **kwargs):
    return output(SDK / 'platform-tools/adb', '-s', SERIAL, *args, **kwargs)


def tv_adb(*args):
    return output(SDK / 'platform-tools/adb', '-s', TV_SERIAL, *args)


def verify_tv():
    require(tv_adb('get-state') == 'device')
    require(tv_adb('shell', 'getprop', 'ro.kernel.qemu') == '1')
    require(tv_adb('emu', 'avd', 'name').splitlines()[0] == TV_AVD)
    require(tv_adb('shell', 'getprop', 'sys.boot_completed') == '1')
    require(tv_adb('shell', 'pm', 'has-feature', 'android.software.leanback') == 'true')


def verify_phone():
    require(adb('get-state') == 'device')
    require(adb('get-serialno') == SERIAL)
    require(adb('shell', 'getprop', 'ro.kernel.qemu') == '1')
    require(adb('emu', 'avd', 'name').splitlines()[0] == AVD)
    require(adb('shell', 'getprop', 'sys.boot_completed') == '1')
    require(adb('shell', 'getprop', 'ro.build.version.sdk') == '36')
    require('tv' not in adb('shell', 'getprop', 'ro.build.characteristics').split(','))


@contextlib.contextmanager
def reverse(port, *, reuse=False, phone=False):
    run = adb if phone else tv_adb
    if phone:
        require(port == 5277)
        verify_phone()
    target = f'tcp:{port}'
    existing = [row.split()[-2:] for row in run('reverse', '--list').splitlines()]
    matches = [pair for pair in existing if len(pair) == 2 and pair[0] == target]
    if matches:
        require(reuse and matches == [[target, target]])
        yield
        return
    run('reverse', '--no-rebind', target, target)
    try:
        yield
    finally:
        (verify_phone if phone else verify_tv)()
        current = run('reverse', '--list').splitlines()
        if any(row.split()[-2:] == [target, target] for row in current):
            run('reverse', '--remove', target)


@contextlib.contextmanager
def avd_browser(ipc):
    # The QR stays on the private IPC socket. The guest first tells us only
    # which physical interface and port the production listener selected.
    ipc.settimeout(35)
    with ipc.makefile('rb', buffering=0) as source:
        hello = source.readline(96).decode('ascii')
    match = re.fullmatch(r'avd (10\.0\.2\.\d{1,3}) ([1-9]\d{3,4})\n', hello)
    require(match)
    address, port = match.groups()
    require(1024 < int(port) <= 65535 and int(port) != 5277)
    require(ipaddress.IPv4Address(address) in ipaddress.IPv4Network('10.0.2.0/24'))
    verify_tv()
    require(re.fullmatch(r'[1-9]\d*', tv_adb('shell', 'pidof', PACKAGE)))
    interfaces = tv_adb('shell', 'ip', '-o', '-4', 'addr', 'show')
    require(any(re.search(r'^[0-9]+:\s+(?:eth|wlan)\d+\s+inet\s+' +
                          re.escape(address) + r'/', row)
                for row in interfaces.splitlines()))
    # adb binds an unused local port. The guest accepts on its loopback
    # address at the same port as Connect, strictly for this test process.
    forward = tv_adb('forward', '--no-rebind', 'tcp:0', 'tcp:' + port)
    require(forward.isdecimal() and 1024 < int(forward) <= 65535)
    try:
        ipc.settimeout(None)
        ipc.sendall(b'ready\n')
        yield ['--avd', address, port, forward]
    finally:
        verify_tv()
        tv_adb('forward', '--remove', 'tcp:' + forward)


def check_kernel(kernel, play_on_tv):
    require(b'package:jellume/main.dart' in kernel)
    if play_on_tv:
        require(PHONE_TARGET.encode() in kernel and b'CONNECT_CAMERA_PHONE' in kernel
                and b'package:integration_test/' not in kernel)
    else:
        require(b'integration_test/' not in kernel)


def check_apk(apk, *, play_on_tv=False):
    step('Verify performance debug APK')
    aapt = shutil.which('aapt') or max((SDK / 'build-tools').glob('*/aapt'))
    info = output(aapt, 'dump', 'badging', apk)
    require(f"package: name='{PACKAGE}'" in info and 'application-debuggable' in info
            and "launchable-activity: name='app.altriayu.jellume.MainActivity'" in info
            and "name='android.permission.CAMERA'" in info)
    with zipfile.ZipFile(apk) as archive:
        kernel = archive.read('assets/flutter_assets/kernel_blob.bin')
        check_kernel(kernel, play_on_tv)
    require(os.environ.get('ANDROID_AVD_HOME'))
    require((Path(os.environ['ANDROID_AVD_HOME']) / (AVD + '.ini')).is_file())
    for port in (5562, 5563):
        with socket.socket() as probe:
            # Recently stopped emulators can leave TIME_WAIT entries. Still
            # reject an active listener before starting our disposable AVD.
            probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            probe.bind(('127.0.0.1', port))
            probe.listen(1)


@contextlib.contextmanager
def child(command, cwd, **kwargs):
    process = subprocess.Popen(command, cwd=cwd, start_new_session=True,
                               stderr=subprocess.DEVNULL, **kwargs)
    try:
        yield process
    finally:
        if process.poll() is None:
            # Let tvos_simulator.py restore its temporary pubspec hook.
            os.killpg(process.pid, signal.SIGTERM)
            try:
                process.wait(timeout=20)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()


def wait_boot(process):
    deadline = time.monotonic() + 100
    while time.monotonic() < deadline:
        require(process.poll() is None)
        try:
            if adb('get-state', timeout=3) == 'device':
                if adb('shell', 'getprop', 'sys.boot_completed') == '1':
                    require(adb('shell', 'getprop', 'ro.kernel.qemu') == '1')
                    require(adb('emu', 'avd', 'name').splitlines()[0] == AVD)
                    return
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            pass
        time.sleep(1)
    raise TimeoutError()


def bounds(item):
    x, y, right, bottom = map(int, re.findall(r'-?\d+', item.get('bounds', '')))
    require(0 <= x < right and 0 <= y < bottom)
    return x, y, right, bottom


def scroll_content(nodes, direction):
    # Only use the app's own viewport. Stay clear of status, system navigation,
    # the fixed detail toolbar and the home screen's floating tabs.
    x, y, right, bottom = bounds(nodes[0])
    mid = str((x + right) // 2)
    start, end = (str(y + int((bottom - y) * r)) for r in (.69, .39))
    if direction == 'down':
        start, end = end, start
    adb('shell', 'input', 'swipe', mid, start, mid, end, '540')
    time.sleep(.35)


def locate(label, *, code=False, field=False, observe=False, lowest=False, scroll=None,
           guard=(), content=False):
    step(label)
    deadline = time.monotonic() + 23
    swipes = 0
    scroll_after = time.monotonic() + 2
    while time.monotonic() < deadline:
        # No persistent UI dump, even while the confirmation code is visible.
        xml = adb('shell', '-tt', 'uiautomator', 'dump', '/dev/tty')
        if '<hierarchy' not in xml or '</hierarchy>' not in xml:
            time.sleep(.3)
            continue
        tree = ET.fromstring(xml[xml.index('<hierarchy'):xml.index('</hierarchy>') + 12])
        nodes = [item for item in tree.iter('node') if item.get('package') == PACKAGE]
        if guard and not any(line in guard for node in nodes
                             for key in ('content-desc', 'text')
                             for line in node.get(key, '').strip().splitlines()):
            time.sleep(.3)
            continue
        matches = []
        for item in nodes:
            if field and item.get('class') == 'android.widget.EditText' and item.get('focused') == 'true':
                return
            for value in (item.get('content-desc', ''), item.get('text', '')):
                if code:
                    match = re.search(r'(?<!\d)\d{6}(?!\d)', value)
                    if match:
                        return match.group()
                elif not field and label in value.strip().splitlines():
                    if observe:
                        return
                    matches.append(bounds(item))
                    break
            if matches and not lowest and not content:
                break
        if matches:
            if content:
                viewport = bounds(nodes[0])
                left, top, edge, base = viewport
                height = base - top
                # UIAutomator can expose a Flutter node painted underneath the
                # three-button Android navigation bar. Its center would send
                # Back instead of selecting the playback target on a short AVD.
                x, y, right, bottom = min(matches, key=lambda box: abs(box[1] + box[3] - top - base))
                ratio = ((y + bottom) / 2 - top) / height
                require(left <= x < right <= edge)
                print(f'viewport={viewport} bounds={(x, y, right, bottom)}', flush=True)
                if not .20 <= ratio <= .75:
                    require(swipes < 3)
                    scroll_content(nodes, 'down' if ratio < .20 else 'up')
                    swipes += 1
                    scroll_after = time.monotonic() + 2
                    continue
            else:
                x, y, right, bottom = max(matches, key=lambda rect: rect[3])
            point = (str((x + right) // 2), str((y + bottom) // 2))
            adb('shell', 'input', 'tap', *point)
            return point
        if nodes and scroll and swipes < 3 and time.monotonic() >= scroll_after:
            scroll_content(nodes, scroll)
            swipes += 1
            scroll_after = time.monotonic() + 2
        time.sleep(.3)
    raise TimeoutError()


def phone_pid():
    try:
        value = adb('shell', 'pidof', PACKAGE)
    except subprocess.CalledProcessError as error:
        if error.returncode == 1:
            return None
        raise
    if not value:
        return None
    require(re.fullmatch(r'[1-9]\d*', value))
    return value


def pause_phone(pid, point=None):
    # The system UI dumper needs a whole second of idle time. The moving
    # scrubber sends accessibility updates more frequently. Pause the
    # verified remote session first, then locate Play while the clock is
    # stopped. Its on-screen Pause counterpart shares the same hit target.
    phone = Phone(SDK)
    phone.pid = pid
    phone.verify(process=True)
    deadline = time.monotonic() + 6
    while True:
        data = phone.record()
        if (phone.active() == 1 and f'ownerPid={pid},' in data
                and 'active=true' in data and 'volumeType=REMOTE' in data
                and any('metadata:' in row and 'Fixture TV' in row and '星际漫游' in row
                        for row in data.splitlines())
                and re.search(r'state=PlaybackState.*?\bstate=(?:PLAYING\()?3\)?,', data)):
            break
        require(time.monotonic() < deadline)
        time.sleep(.2)
    phone.verify(process=True)
    if point is None:
        result = phone.run('shell', '-T', "cmd media_session monitor 'Jellume Connect'",
                           data='pause\nq\n')
        require('Monitoring session Jellume Connect' in result and 'Failed to dispatch' not in result)
    else:
        require(len(point) == 2 and all(n.isdecimal() for n in point))
        focus = phone.run('shell', 'dumpsys window | grep -m1 mCurrentFocus')
        require(PACKAGE + '/' in focus)
        adb('shell', 'input', 'tap', *point)


def play_from_phone(ipc, stream):
    # No protocol commands or player controls are injected by the TV test.
    # Launch from the phone's English library and verify the TV's own title.
    verify_phone()
    pid = phone_pid()
    require(pid)
    ipc.settimeout(90)
    locate('Minimize')
    locate('A Journey Beyond', scroll='up', content=True)
    locate('Play on · This device', scroll='up', content=True)
    locate('Play on Fixture TV', observe=True)
    locate('Play from the start on TV')
    step('Verify TV native startup')
    require(stream.readline(64) == b'playing\n')
    step('Verify pause on the TV from the named Android remote session')
    pause_phone(pid)
    require(stream.readline(64) == b'paused\n')
    locate('Play on · This device', observe=True)
    adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
    locate('Jellume Connect is connected', scroll='down')
    locate('Now playing', lowest=True)
    controls = ('Speed', 'Playback position', 'Subtitles', 'Audio tracks')
    point = locate('Play', guard=controls)
    step('Verify screen resume on the TV')
    require(stream.readline(64) == b'resumed\n')
    step('Pause')
    pause_phone(pid, point)
    step('Verify screen pause on the TV')
    require(stream.readline(64) == b'paused\n')
    locate('Play', guard=controls)
    step('Verify resume on the TV')
    require(stream.readline(64) == b'resumed\n')
    step('Stop only the isolated phone app and verify the TV clock')
    verify_phone()
    require(phone_pid() == pid)
    adb('shell', 'am', 'force-stop', PACKAGE)
    deadline = time.monotonic() + 4
    while (remaining := phone_pid()) is not None:
        require(remaining == pid and time.monotonic() < deadline)
        time.sleep(.15)
    verify_phone()
    ipc.sendall(b'stopped\n')
    require(stream.readline(64) == b'independent\n')


def android(ipc, apk, directory, *, play_on_tv=False):
    ipc.settimeout(40)
    with ipc.makefile('rb') as stream:
        png = base64.b64decode(stream.readline(2**21).strip(), validate=True)
        require(png.startswith(b'\x89PNG\r\n\x1a\n'))
        frame = directory / 'camera.png'
        frame.write_bytes(png)
        step('Boot isolated Android camera emulator')
        command = [SDK / 'emulator/emulator', '-avd', AVD, '-port', '5562',
                   '-no-window', '-no-snapshot', '-no-audio', '-gpu', 'host',
                   '-feature', 'GuestAngle,Vulkan', '-memory', '2304', '-cores', '3',
                   '-no-boot-anim', '-read-only', '-camera-back', 'imagefile:' + str(frame)]
        with child(command, directory, stdout=subprocess.DEVNULL) as emulator, contextlib.ExitStack() as phone:
            wait_boot(emulator)
            if play_on_tv:
                phone.enter_context(reverse(5277, phone=True))
            step('Install and launch performance app')
            require('Success' in adb('install', '-r', '-t', apk, timeout=45))
            require('Success' in adb('shell', 'pm', 'clear', PACKAGE))
            adb('shell', 'pm', 'grant', PACKAGE, 'android.permission.CAMERA')
            adb('shell', 'input', 'keyevent', 'KEYCODE_WAKEUP')
            adb('shell', 'wm', 'dismiss-keyguard')
            adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/app.altriayu.jellume.MainActivity')
            locate('Home')
            locate('Jellume Connect')
            locate('Scan to connect')
            code = locate('Read controller confirmation', code=True)
            frame.unlink()
            ipc.sendall(code.encode() + b'\n')
            require(stream.readline(64) == b'approved\n')
            locate('Search')
            locate('Wait for focused phone keyboard', field=True)
            adb('shell', 'input', 'text', '02')
            step('Verify unsubmitted TV draft')
            require(stream.readline(64) == b'submit\n')
            adb('shell', 'input', 'keyevent', 'KEYCODE_ENTER')
            step('Verify TV search result')
            require(stream.readline(64) == b'passed\n')
            if play_on_tv:
                play_from_phone(ipc, stream)


def arguments(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    tv = parser.add_mutually_exclusive_group(required=True)
    tv.add_argument('--device', help='Booted tvOS simulator UUID')
    tv.add_argument('--tv-android', choices=[TV_SERIAL])
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument('--android', choices=[SERIAL])
    modes.add_argument('--browser', choices=['webkit', 'chrome'])
    parser.add_argument('--apk', type=Path)
    parser.add_argument('--search-only', action='store_true')
    parser.add_argument('--play-on-tv', action='store_true')
    args = parser.parse_args(argv)
    if bool(args.android) != bool(args.apk):
        parser.error('--apk is required only with --android')
    if not args.browser and (args.search_only or args.tv_android):
        parser.error('--tv-android and --search-only require --browser')
    if args.play_on_tv and not (args.android and args.device):
        parser.error('--play-on-tv requires --android with a tvOS simulator')
    return args


def tv_command(args, port, directory):
    definitions = [
        f'CAMERA_PORT={port}',
        'CAMERA_SIM=' + (args.device or TV_AVD),
        'CAMERA_BROWSER=' + str(bool(args.browser)).lower(),
        'CAMERA_SEARCH_ONLY=' + str(args.search_only).lower(),
    ]
    if args.play_on_tv:
        definitions.append('CAMERA_PLAY_ON_TV=true')
    if args.tv_android:
        return [sys.executable, ROOT / 'tool/run_android_test.py', TV_SERIAL,
                '--mode', 'debug', '--target', TV_TARGET, '--output', directory / 'report.json',
                *[f'--define={value}' for value in definitions]]
    return [sys.executable, ROOT / 'tool/tvos_simulator.py', 'drive', '-d', args.device,
            '--driver=test_driver/integration_test.dart', '--target=' + TV_TARGET, '--debug',
            *[f'--dart-define={value}' for value in definitions]]


def main():
    args = arguments()
    os.umask(0o077)
    if args.tv_android:
        step('Verify dedicated Android TV emulator')
        verify_tv()
    else:
        step('Verify booted tvOS simulator')
        listing = json.loads(output('xcrun', 'simctl', 'list', 'devices', 'available', '--json'))
        require(any(d['udid'] == args.device and d['state'] == 'Booted'
                    for runtime, devices in listing['devices'].items()
                    if '.tvOS-' in runtime for d in devices))
    with tempfile.TemporaryDirectory() as tmp, socket.socket() as listener, contextlib.ExitStack() as stack:
        directory = Path(tmp)
        if args.android:
            apk = directory / 'performance.apk'
            shutil.copyfile(args.apk, apk)
            check_apk(apk, play_on_tv=args.play_on_tv)
        listener.bind(('127.0.0.1', 0))
        listener.listen(1)
        listener.settimeout(1)
        port = listener.getsockname()[1]
        if args.tv_android:
            step('Prepare isolated fixture and IPC')
            stack.enter_context(reverse(5277, reuse=True))
            stack.enter_context(reverse(port))
        command = tv_command(args, port, directory)
        step('Wait for TV application and initial focus')
        env = dict(os.environ)
        if args.tv_android:
            env.update(ANDROID_HOME=str(SDK), ANDROID_SERIAL=TV_SERIAL)
        with child(command, directory, env=env, stdout=subprocess.DEVNULL) as tv:
            deadline = time.monotonic() + 600
            while True:
                require(tv.poll() is None and time.monotonic() < deadline)
                try:
                    ipc, _ = listener.accept()
                    break
                except socket.timeout:
                    continue
            listener.close()
            with ipc:
                if args.browser:
                    step('Verify TV QR and browser route')
                    route = avd_browser(ipc) if args.tv_android else contextlib.nullcontext([])
                    with route as avd:
                        if avd and args.browser == 'webkit':
                            step('Android TV + WebKit only: Playwright relays WS frames to the real emulator socket')
                        else:
                            step('Using the browser WebSocket implementation')
                        step('Verify one-time approval, composition, draft, search and release'
                             if args.search_only else 'Verify browser pairing, Chinese draft and TV search')
                        web_command = ['node', ROOT / 'test/support/connect_camera_web.mjs',
                                       args.browser, *avd]
                        if args.search_only:
                            web_command.append('--search-only')
                        with child(web_command, directory, stdin=ipc, stdout=ipc) as web:
                            status = web.wait(timeout=120)
                            if status:
                                step(f'Browser checkpoint {status}')
                                raise RuntimeError()
                else:
                    android(ipc, apk, directory, play_on_tv=args.play_on_tv)
            step('Wait for integration driver')
            require(tv.wait(timeout=90) == 0)
    step('Passed')


if __name__ == '__main__':
    def stop(*_):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, stop)
    try:
        main()
    except (Exception, KeyboardInterrupt) as error:
        sys.exit(f'Failed during {stage} ({type(error).__name__})')
