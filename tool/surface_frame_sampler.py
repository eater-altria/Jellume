"""Collect actual SurfaceFlinger presents for the isolated Flutter test layer.

FrameTimeline does not record continuous Flutter SurfaceView frames on every
Android version. Poll --latency (a 128-frame ring) and deduplicate presents.
Only BROWSE_BENCH markers from the test's stdout delimit active gestures.
"""
import json
import re
import shlex
import subprocess
import threading


class SurfaceFrameSampler:
    def __init__(self, adb, device, output, native_input=False):
        self.adb = [adb, '-s', device, 'shell', 'dumpsys', 'SurfaceFlinger']
        self.output = output
        self.native_input = native_input
        self.layer = None
        self.segments = {}
        self.samples = set()
        self.stop = threading.Event()
        self.thread = None
        self.error = None
        self.baseline = 0
        self.native = {}

    def motion(self, edge, millis):
        self.native[edge] = int(millis) * 1000000

    def read(self):
        result = subprocess.check_output(
            [*self.adb, '--latency', shlex.quote(self.layer)], text=True, timeout=5)
        rows = [tuple(map(int, line.split())) for line in result.splitlines()
                if re.fullmatch(r'\d+\s+\d+\s+\d+', line.strip())]
        # Columns: desiredPresentTime, actualPresentTime, frameReadyTime.
        return {row[1] for row in rows if 0 < row[1] < 2**63 - 1}

    def poll(self):
        try:
            while not self.stop.wait(.3):
                self.samples.update(self.read())
        except Exception as error:
            self.error = str(error)

    def marker(self, edge, name):
        if edge == 'BEGIN':
            if self.thread and self.thread.is_alive():
                raise RuntimeError('Previous frame sampler is still running')
            self.error = None
            listing = subprocess.check_output([*self.adb, '--list'], text=True)
            layers = [line for line in listing.splitlines()
                      if 'SurfaceView[app.altriayu.jellume.performance/' in line
                      and '(BLAST)' in line]
            if len(layers) != 1:
                raise RuntimeError('Expected one isolated Flutter SurfaceView')
            self.layer = layers[0].replace('RequestedLayerState{', '').split(' parentId=')[0]
            self.baseline = max(self.read(), default=0)
            self.samples = set()
            self.native = {}
            self.stop.clear()
            self.thread = threading.Thread(target=self.poll, daemon=True)
            self.thread.start()
        else:
            self.stop.set()
            if self.thread:
                self.thread.join(timeout=6)
            self.samples.update(self.read())
            self.segments[name] = {
                'layer': self.layer,
                'present_ns': sorted(t for t in self.samples if t > self.baseline),
                'error': self.error,
                'native_input_ns': dict(self.native),
                'native_input': self.native_input,
            }
            self.save()

    def save(self):
        self.output.parent.mkdir(parents=True, exist_ok=True)
        self.output.write_text(json.dumps(self.segments, indent=2))

    def close(self):
        self.stop.set()
        if self.thread:
            self.thread.join(timeout=6)
        self.save()
