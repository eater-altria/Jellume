"""Run the Issue #20 TV simulator test against MobileSafari via XCUITest.

Start the synthetic fixture server and the dedicated Jellume-Connect-Duo and
Jellume-Connect-tvOS simulators first. Their UDIDs live in .tmp/connect/
under duo-sim and tv-sim. Then run python3 tool/connect_safari_check.py.
Use --build-only to prepare and validate the disposable test bundle in isolation.
Submit once with the keyboard's action key by default, or use --submit
button to test the Safari page's button independently. With --tv-android
emulator-5560 a loopback adapter crosses the dedicated Android TV AVD's
NAT. Both the web page and its WebSocket run inside MobileSafari.

This checks committed Unicode input and delayed submission. XCUITest cannot
create marked IME text. The separate Playwright test covers composition.
"""

import argparse
import contextlib
import http.server
import ipaddress
import json
import os
from pathlib import Path
import plistlib
import re
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

import connect_camera_check as camera

ROOT = camera.ROOT
TOOLS = ROOT / 'tool/connect_safari'
SCRATCH = ROOT / '.tmp/connect'
LOOPBACK = '127.0.0.1'
PROJECT = 'JellumeSafariCheck'
require = camera.require
step = camera.step


def simulator(file, name, platform):
    udid = (SCRATCH / file).read_text().strip()
    require(re.fullmatch(r'[0-9A-Fa-f-]{36}', udid))
    listing = json.loads(camera.output('xcrun', 'simctl', 'list', 'devices', 'available', '--json'))
    require(any(device['udid'] == udid and device['name'] == name and device['state'] == 'Booted'
                for runtime, devices in listing['devices'].items() if f'.{platform}-' in runtime
                for device in devices))
    return udid


def prepare(tmp, phone, control, submit):
    # No test host, QR or credentials exist during project generation or build.
    step('Generate standalone XCUITest bundle')
    shutil.copyfile(TOOLS / 'SafariCheck.m', tmp / 'SafariCheck.m')
    pod = Path(shutil.which('pod')).resolve()
    gem_home = pod.parent.parent / 'libexec'
    ruby = Path((gem_home / 'bin/pod').read_text().splitlines()[0].removeprefix('#!'))
    require(ruby.is_file() and any((gem_home / 'gems').glob('xcodeproj-*')))
    subprocess.run([ruby, TOOLS / 'project.rb'], cwd=tmp, env={**os.environ, 'GEM_HOME': str(gem_home)},
                   timeout=30, stdout=subprocess.DEVNULL, check=True)
    step('Build the UI test runner for the dedicated iOS simulator')
    destination = 'platform=iOS Simulator,id=' + phone
    result = subprocess.run(
        ['xcodebuild', 'build-for-testing', '-quiet', '-project', PROJECT + '.xcodeproj',
         '-scheme', PROJECT, '-sdk', 'iphonesimulator', '-destination', destination,
         '-derivedDataPath', tmp / 'DerivedData', 'ONLY_ACTIVE_ARCH=YES'],
        cwd=tmp, timeout=240, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, errors='replace')
    if result.returncode:
        for line in [s for s in result.stdout.splitlines() if 'error:' in s][:6]:
            print(line[:320], file=sys.stderr)
        raise RuntimeError()
    products = tmp / 'DerivedData/Build/Products'
    run, = products.glob('*.xctestrun')
    plan = plistlib.loads(run.read_bytes())
    if 'TestConfigurations' in plan:
        config, = plan['TestConfigurations']
        target, = config['TestTargets']
    else:
        target = plan[PROJECT]
    target.update(SystemAttachmentLifetime='keepNever', UserAttachmentLifetime='keepNever',
                  ParallelizationEnabled=False)
    target.setdefault('EnvironmentVariables', {}).update(
        CHECK_PHONE=phone, CHECK_CONTROL=str(control),
        CHECK_SUBMIT=submit)
    run.write_bytes(plistlib.dumps(plan))
    runner, = products.glob('*-iphonesimulator/*-Runner.app/Info.plist')
    runner_id = plistlib.loads(runner.read_bytes())['CFBundleIdentifier']
    require(runner_id == 'app.altriayu.jellume.SafariCheck.xctrunner')
    return runner_id, [
        'xcodebuild', 'test-without-building', '-xctestrun', run, '-destination', destination,
        '-parallel-testing-enabled', 'NO', '-collect-test-diagnostics', 'never',
        '-resultBundlePath', tmp / 'Safari.xcresult',
    ]


def validate_link(line):
    match = re.fullmatch(rb'http://([0-9.]+):([1-9][0-9]{3,4})/connect#[0-9a-zA-Z_-]{43}\n', line)
    require(match)
    address = ipaddress.IPv4Address(match[1].decode('ascii'))
    require(not address.is_loopback and not address.is_unspecified and not address.is_multicast)
    require(1024 < int(match[2]) <= 65535 and int(match[2]) != 5277)
    local = re.findall(r'^\s*inet ([0-9.]+) ', camera.output('/sbin/ifconfig'), re.M)
    require(str(address) in local)
    return line[:-1].decode('ascii')


def local_avd_link(line, address, port, local):
    require(re.fullmatch(rb'[1-9][0-9]{3,4}\n', local) and 1024 < int(local) <= 65535)
    require(re.fullmatch(r'10\.0\.2\.\d{1,3}', address))
    require(re.fullmatch(r'[1-9]\d{3,4}', port) and 1024 < int(port) <= 65535)
    prefix = f'http://{address}:{port}/connect#'.encode('ascii')
    require(line.startswith(prefix))
    fragment = line[len(prefix):]
    require(re.fullmatch(rb'[0-9a-zA-Z_-]{43}\n', fragment))
    return f'http://{LOOPBACK}:{int(local)}/connect#' + fragment[:-1].decode('ascii')


@contextlib.contextmanager
def tv_route(ipc, android, tmp):
    if not android:
        with ipc.makefile('rb') as tv:
            yield tv, validate_link(tv.readline(256))
        return
    # Restrict the adapter to the interface, forward and QR of this same
    # emulator process. No proxies or DNS settings are changed on the Mac.
    with camera.avd_browser(ipc) as (_, address, port, forward):
        ipc.settimeout(90)
        cmd = ['node', TOOLS / 'avd.mjs', address, port, forward]
        with camera.child(cmd, tmp, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as relay, \
                ipc.makefile('rb') as tv, relay.stdin, relay.stdout:
            require(select.select([relay.stdout], [], [], 10)[0])
            local = relay.stdout.readline(8)
            yield tv, local_avd_link(tv.readline(256), address, port, local)


class Redirect(http.server.BaseHTTPRequestHandler):
    timeout = 3

    def log_message(self, *_):
        pass

    def do_GET(self):
        if (self.path != '/issue20' or self.headers.get('Host') != f'{LOOPBACK}:{self.server.server_port}'
                or 'iPhone' not in self.headers.get('User-Agent', '') or not self.server.target):
            self.send_error(404)
            return
        location, self.server.target = self.server.target, None
        self.send_response(302)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Pragma', 'no-cache')
        self.send_header('Referrer-Policy', 'no-referrer')
        self.send_header('Location', location)
        self.send_header('Content-Length', '0')
        self.end_headers()


class RedirectServer(http.server.HTTPServer):
    target = None
    timeout = 1

    def handle_error(self, *_):
        self.target = None
        raise RuntimeError() from None


def listener():
    sock = socket.socket()
    sock.bind((LOOPBACK, 0))
    sock.listen(1)
    sock.settimeout(1)
    return sock


def accept(sock, process, timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline and process.poll() is None:
        try:
            client, _ = sock.accept()
            sock.close()
            client.settimeout(65)
            return client
        except socket.timeout:
            continue
    raise TimeoutError()


def check_submission(ipc, tv, ui, events, submit):
    step('Check the Safari draft and issue a single ' + submit + ' action')
    ui.sendall(b'submit\n')
    action = events.readline(32)
    if action == b'draft-lost\n':
        step('Safari draft changed before the submit action')
    elif action == b'button-unavailable\n':
        step('Safari search button is absent, disabled or obscured')
    require(action == submit.encode('ascii') + b'\n')
    step('Wait for XCUITest to dispatch ' + submit)
    require(events.readline(32) == b'action-sent\n')
    step('Observe whether the web input closes after a single action')
    outcome = events.readline(32)
    if outcome == b'closed\n':
        step('Safari input closed, checking the disconnected page')
        outcome = events.readline(32)
        require(outcome in (b'released\n', b'reopened\n', b'no-disconnect\n'))
    else:
        require(outcome in (b'open-keyboard\n', b'open-no-keyboard\n'))
    messages = {
        b'open-keyboard\n': 'Safari input stayed open with the keyboard visible',
        b'open-no-keyboard\n': 'Safari input stayed open without a visible keyboard',
        b'reopened\n': 'Safari input reopened after submission',
        b'no-disconnect\n': 'Safari input closed without the disconnected page',
        b'released\n': 'Safari input closed and the disconnected page appeared',
    }
    step(messages[outcome])
    step('Wait for TV search result and one-time listener cleanup')
    try:
        result = tv.readline(32)
        if not result:
            step('TV integration ended before confirming search and cleanup')
        elif result != b'passed\n':
            step('Unexpected TV checkpoint after the submit action')
        require(result == b'passed\n')
        step('TV confirmed search and cleanup, verifying the Safari outcome')
        require(outcome == b'released\n')
        ipc.sendall(b'released\n')
    finally:
        # Closing the test runner earlier would itself drop the connection.
        ui.sendall(b'finish\n')


def check_search(ipc, tv, control, redirect, runner, submit, phone):
    with accept(control, runner, 85) as ui, ui.makefile('rb') as events:
        require(events.readline(32) == b'ready\n')
        step('Open MobileSafari through a one-shot local redirect')
        # Open only the loopback bootstrap, never the actual QR on the
        # command line. Let the runner wait for foreground independently of
        # the browser's animation / keyboard idle heuristics.
        require(phone == simulator('duo-sim', 'Jellume-Connect-Duo', 'iOS'))
        subprocess.run(['xcrun', 'simctl', 'openurl', phone,
                        f'http://{LOOPBACK}:{redirect.server_port}/issue20'],
                       timeout=15, check=True, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL)
        ui.sendall(b'open\n')
        deadline = time.monotonic() + 40
        while redirect.target:
            require(runner.poll() is None and time.monotonic() < deadline)
            redirect.handle_request()
        redirect.server_close()
        require(events.readline(32) == b'opened\n')
        step('Read the confirmation from the Safari page')
        code = events.readline(32)
        if code in (b'alert\n', b'no-code\n', b'no-page\n'):
            step('Safari checkpoint ' + code.decode('ascii').strip())
        require(re.fullmatch(rb'[0-9]{6}\n', code))
        step('Verify matching TV code and grant text input only')
        ipc.sendall(code)
        require(tv.readline(32) == b'approved\n')
        ui.sendall(b'approved\n')
        step('Focus the automatically presented input field')
        require(events.readline(32) == b'focused\n')
        # The host calls its pre-commit barrier "composing". Here it verifies
        # quiet focus before committed input, not an IME composition event.
        step('Verify focus alone causes neither edits nor searches')
        ipc.sendall(b'composing\n')
        require(tv.readline(32) == b'commit\n')
        step('Type committed Chinese text with XCUITest')
        ui.sendall(b'commit\n')
        require(events.readline(32) == b'typed\n')
        step('Verify the TV sees the draft before searching')
        require(tv.readline(32) == b'submit\n')
        check_submission(ipc, tv, ui, events, submit)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--build-only', action='store_true')
    parser.add_argument('--submit', choices=['return', 'button'], default='return')
    parser.add_argument('--tv-android', choices=[camera.TV_SERIAL])
    args = parser.parse_args()
    os.umask(0o077)
    step('Verify dedicated simulators')
    phone = simulator('duo-sim', 'Jellume-Connect-Duo', 'iOS')
    television = None
    if not args.build_only:
        if args.tv_android:
            camera.verify_tv()
        else:
            television = simulator('tv-sim', 'Jellume-Connect-tvOS', 'tvOS')
    root = SCRATCH / 'safari-ui'
    root.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root) as directory, listener() as control, \
            RedirectServer((LOOPBACK, 0), Redirect) as redirect, listener() as tv_socket, \
            contextlib.ExitStack() as routes:
        tmp = Path(directory)
        runner_id, command = prepare(tmp, phone, control.getsockname()[1], args.submit)
        if args.build_only:
            step('Standalone XCUITest build passed')
            return
        host = argparse.Namespace(device=television, tv_android=args.tv_android, browser='safari',
                                  search_only=True, play_on_tv=False)
        port = tv_socket.getsockname()[1]
        env = dict(os.environ)
        if args.tv_android:
            step('Prepare the dedicated Android TV emulator and local test ports')
            routes.enter_context(camera.reverse(5277, reuse=True))
            routes.enter_context(camera.reverse(port))
            env.update(ANDROID_HOME=str(camera.SDK), ANDROID_SERIAL=camera.TV_SERIAL)
        step('Wait for the TV simulator and its search-only QR')
        with camera.child(camera.tv_command(host, port, tmp), tmp, env=env,
                          stdout=subprocess.DEVNULL) as tv_process:
            with accept(tv_socket, tv_process, 600) as ipc, tv_route(ipc, args.tv_android, tmp) as (tv, target):
                redirect.target = target
                step('Start the UI test on the dedicated iOS simulator')
                try:
                    with camera.child(command, tmp, stdout=subprocess.DEVNULL) as runner:
                        check_search(ipc, tv, control, redirect, runner, args.submit, phone)
                        step('Wait for XCUITest')
                        require(runner.wait(timeout=60) == 0)
                finally:
                    redirect.target = None
                    subprocess.run(['xcrun', 'simctl', 'uninstall', phone, runner_id],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20)
            step('Wait for the TV integration driver')
            require(tv_process.wait(timeout=90) == 0)
    step('MobileSafari one-time search passed')


if __name__ == '__main__':
    def stop(*_):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, stop)
    try:
        main()
    except (Exception, KeyboardInterrupt) as error:
        sys.exit(f'Failed during {camera.stage} ({type(error).__name__})')
