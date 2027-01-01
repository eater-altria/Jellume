"""Select dart_smb2's tvOS simulator slice only for this flutter-tvos run."""
import fcntl
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SPEC = ROOT / 'pubspec.yaml'
SIMULATOR = b"""
hooks:
  user_defines:
    dart_smb2:
      tvos_simulator: true
"""


def simulator_args(args):
    if not args:
        return ['build', 'tvos', '--simulator', '--debug']
    if args[:2] == ['build', 'tvos'] and '--simulator' in args:
        return args
    if args[0] in ('drive', 'run') and '-d' in args:
        index = args.index('-d') + 1
        listing = json.loads(subprocess.check_output(
            ['xcrun', 'simctl', 'list', 'devices', 'available', '--json']
        ))
        tvs = {device['udid'] for runtime, devices in listing['devices'].items()
               if '.tvOS-' in runtime for device in devices}
        if index < len(args) and args[index] in tvs:
            return args
    raise SystemExit('Expected build tvos --simulator or drive/run -d TV_SIMULATOR_UDID')


def main():
    args = simulator_args(sys.argv[1:])
    # Both arm64 device and simulator look identical to Dart build hooks.
    # The hook runner reads the workspace pubspec, not pubspec_overrides.
    with SPEC.open('r+b') as spec:
        fcntl.flock(spec, fcntl.LOCK_EX | fcntl.LOCK_NB)
        before = spec.read()
        if re.search(b'^hooks:', before, re.MULTILINE):
            raise SystemExit('Merge the dart_smb2 simulator define into the existing hooks block.')
        def stop(*_):
            raise KeyboardInterrupt
        signal.signal(signal.SIGTERM, stop)
        try:
            spec.write(SIMULATOR)
            spec.flush()
            return subprocess.call(
                ['flutter-tvos', *args], cwd=ROOT,
                env={**os.environ, 'FLUTTER_DART_DATA_ASSETS': 'true'},
            )
        finally:
            current = SPEC.read_bytes()
            if current == before + SIMULATOR:
                spec.truncate(len(before))
            elif current.count(SIMULATOR) == 1:
                # Preserve any concurrent edit to the rest of the manifest.
                SPEC.write_bytes(current.replace(SIMULATOR, b''))
            elif b'tvos_simulator:' in current:
                raise RuntimeError('Review concurrent pubspec edits before building for a device.')


if __name__ == '__main__':
    sys.exit(main())
