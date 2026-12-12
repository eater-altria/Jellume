"""Run isolated Android playback tests with real notification/PiP system UI.

Requires the synthetic fixture on 127.0.0.1:5277 and its adb reverse mapping.
Only this runner's extra 5278 reverse mapping is removed on exit.
"""
import argparse
from contextlib import contextmanager
import io
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import secrets
import subprocess
import sys
import threading
import time
import xml.etree.ElementTree as ET


@contextmanager
def window_server(adb, handler):
    with ThreadingHTTPServer(("127.0.0.1", 5278), handler) as server:
        adb("reverse", "--no-rebind", "tcp:5278", "tcp:5278")
        try:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                yield
            finally:
                server.shutdown()
        finally:
            adb("reverse", "--remove", "tcp:5278")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    package = "app.altriayu.jellume.performance"
    token = secrets.token_hex(16)

    def adb(*command):
        return subprocess.check_output(["adb", "-s", args.device, *command], text=True)

    def pinned_bounds():
        # Inspect only the test task; never print other task names or UI text.
        tasks = adb("shell", "dumpsys", "activity", "activities")
        for task in re.split(r"(?=\* Task\{)", tasks):
            if "mode=pinned" in task.split("\n", 1)[0] and package in task:
                match = re.search(r"mBounds=Rect\((\d+), (\d+) - (\d+), (\d+)\)", task)
                if match:
                    return tuple(map(int, match.groups()))
                raise RuntimeError("Pinned test task has no readable bounds")
        return None

    def pip_button(close):
        bounds = pinned_bounds()
        if not bounds:
            raise RuntimeError("Test task is not pinned")
        left, top, right, bottom = bounds
        manufacturer = adb("shell", "getprop", "ro.product.manufacturer").strip().lower()
        if manufacturer == "xiaomi":
            # HyperOS's system surface is absent from uiautomator XML. These
            # positions are checked against crops of this synthetic video only.
            def whites(frame, box):
                region = frame.crop(tuple(int(value * extent) for value, extent in
                                          zip(box, (frame.width, frame.height, frame.width, frame.height))))
                return sum(min(pixel[:3]) > 230 for pixel in region.getdata())
            for _ in range(12):
                bounds = pinned_bounds()
                if not bounds:
                    raise RuntimeError("System menu unexpectedly restored fullscreen")
                left, top, right, bottom = bounds
                frame = capture_pip(bounds, "menu")
                visible = whites(frame, (.05, .1, .18, .3)) > 20
                button_visible = close or whites(frame, (.43, .72, .57, .88)) > 20
                if visible and button_visible:
                    x = left + int((right - left) * (.88 if close else .5))
                    y = top + int((bottom - top) * (.2 if close else .8))
                    adb("shell", "input", "tap", str(x), str(y))
                    return
                if not visible:
                    # This blank corner opens the menu without risking its
                    # fullscreen button if a transition has already opened it.
                    adb("shell", "input", "tap", str(left + int((right-left)*.8)),
                        str(top + int((bottom-top)*.6)))
                    time.sleep(.8)
                else:
                    time.sleep(.2)
            raise RuntimeError("HyperOS PiP action did not become visible")
        adb("shell", "input", "tap", str((left + right) // 2), str((top + bottom) // 2))
        time.sleep(.4)
        if not pinned_bounds():
            raise RuntimeError("PiP menu opener unexpectedly restored fullscreen")
        capture_pip(bounds, "menu")
        ui_file = "/data/local/tmp/jellume-pip-test.xml"
        output = adb("shell", "uiautomator", "dump", "--compressed", ui_file)
        if "ERROR" in output:
            raise RuntimeError("System UI hierarchy is not idle during PiP menu capture")
        xml = adb("exec-out", "cat", ui_file)
        adb("shell", "rm", "-f", ui_file)
        start = xml.find("<?xml")
        end = xml.rfind("</hierarchy>") + len("</hierarchy>")
        tree = ET.fromstring(xml[start:end])
        suffixes = ("dismiss", "close") if close else ("action0", "action1", "custom_action")
        for node in tree.iter("node"):
            resource = node.get("resource-id", "")
            description = node.get("content-desc", "")
            matches = any(resource.endswith("/" + suffix) for suffix in suffixes)
            if not close and description in ("播放", "暂停", "Play", "Pause"):
                matches = True
            if close and description in ("关闭", "Close", "关闭画中画"):
                matches = True
            if resource.startswith("com.android.systemui:") and matches:
                coordinates = list(map(int, re.findall(r"\d+", node.get("bounds", ""))))
                if len(coordinates) == 4:
                    x1, y1, x2, y2 = coordinates
                    adb("shell", "input", "tap", str((x1 + x2) // 2), str((y1 + y2) // 2))
                    return
        # Resource IDs vary by OEM. Include only system PiP control identifiers.
        controls = [n.get("resource-id") for n in tree.iter("node")
                    if n.get("resource-id", "").startswith("com.android.systemui:")]
        raise RuntimeError(f"PiP control not found: {controls}")

    def capture_pip(bounds, name):
        # Save only the synthetic video window, never the surrounding desktop.
        frame = subprocess.check_output(["adb", "-s", args.device, "exec-out", "screencap", "-p"])
        from PIL import Image
        image = Image.open(io.BytesIO(frame))
        left, top, right, bottom = bounds
        if right - left > image.width * .8 or bottom - top > image.height * .8:
            raise RuntimeError("Refusing to capture bounds outside a small test window")
        output = root / ".tmp/playback-window"
        output.mkdir(parents=True, exist_ok=True)
        crop = image.crop(bounds)
        crop.save(output / f"pip-{name}.png")
        return crop

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            action = self.path.removeprefix(f"/{token}/")
            result = {}
            try:
                if self.path == f"/{token}/shade":
                    adb("shell", "cmd", "statusbar", "expand-notifications")
                elif self.path == f"/{token}/collapse":
                    adb("shell", "cmd", "statusbar", "collapse")
                elif self.path == f"/{token}/home":
                    adb("shell", "input", "keyevent", "KEYCODE_HOME")
                elif self.path == f"/{token}/foreground":
                    adb("shell", "am", "start", "-n", f"{package}/app.altriayu.jellume.MainActivity")
                elif self.path == f"/{token}/pinned":
                    time.sleep(.7)  # Native mode callback precedes animation end.
                    bounds = pinned_bounds()
                    result = {"pinned": bounds is not None}
                    if bounds:
                        capture_pip(bounds, "video")
                elif self.path == f"/{token}/toggle":
                    pip_button(False)
                elif self.path == f"/{token}/close":
                    pip_button(True)
                else:
                    self.send_error(404)
                    return
                time.sleep(.5)
                self.send_response(200)
            except Exception as error:
                result = {"error": str(error)}
                self.send_response(500)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps(result).encode())
            print(f"System action completed: {action}", flush=True)

    with window_server(adb, Handler):
        process = subprocess.Popen([
            sys.executable, str(root / "tool/run_android_test.py"), args.device,
            "--mode", "debug", "--target", "integration_test/playback_window_native_test.dart",
            "--define", f"WINDOW_TEST_TOKEN={token}",
            "--output", ".tmp/playback-window/native.json",
        ], cwd=root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        for line in process.stdout:
            # Flutter's Android log reader can include unrelated app processes.
            # Keep driver results and failure summaries, discard raw logcat.
            if not re.match(r"\s*[VDIWEF]/", line):
                print(line, end="", flush=True)
        if process.wait():
            raise RuntimeError("Android playback-window test failed; see driver result above")


if __name__ == "__main__":
    main()
