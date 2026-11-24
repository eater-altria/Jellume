"""Loopback-only native touch driver for the isolated browsing benchmark."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import subprocess
import threading


class NativeGestureBridge:
    def __init__(self, adb, device):
        self.adb = [adb, '-s', device]
        command = self.adb

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                try:
                    if self.path != '/swipe':
                        raise ValueError('Unsupported operation')
                    length = int(self.headers.get('Content-Length', 0))
                    if not 0 < length < 512:
                        raise ValueError('Invalid request size')
                    data = json.loads(self.rfile.read(length))
                    values = [int(data[k]) for k in ('x1', 'y1', 'x2', 'y2', 'duration')]
                    if not all(0 <= v <= 10000 for v in values[:4]) or not 1 <= values[4] <= 3000:
                        raise ValueError('Invalid gesture bounds')
                    focus = subprocess.check_output([
                        *command, 'shell', 'dumpsys', 'activity', 'activities'], text=True)
                    if not any('topResumedActivity' in line and
                               'app.altriayu.jellume.performance/' in line
                               for line in focus.splitlines()):
                        raise ValueError('Isolated test app is not foreground')
                    subprocess.run([*command, 'shell', 'input', 'touchscreen', 'swipe',
                                    *map(str, values)], check=True, timeout=6)
                    self.send_response(200)
                except Exception as error:
                    print(f'Native gesture rejected: {type(error).__name__}: {error}', flush=True)
                    self.send_response(400)
                self.send_header('Content-Length', '0')
                self.end_headers()

        self.server = ThreadingHTTPServer(('127.0.0.1', 5278), Handler)
        mappings = subprocess.check_output([*command, 'reverse', '--list'], text=True)
        if 'tcp:5278' in mappings:
            self.server.server_close()
            raise RuntimeError('Port 5278 is already mapped; refusing to replace it')
        subprocess.run([*command, 'reverse', 'tcp:5278', 'tcp:5278'], check=True)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()
        subprocess.run([*self.adb, 'reverse', '--remove', 'tcp:5278'], check=True)
