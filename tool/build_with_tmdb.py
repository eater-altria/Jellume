#!/usr/bin/env python3
"""Pass optional TMDB application access to a Flutter release build."""
import base64
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

NAME = 'TMDB_READ_ACCESS_TOKEN'
KEYCHAIN = 'app.altriayu.jellume.build.tmdb'


def credential(env):
    # Explicitly setting an empty value opts out, even on the signing Mac.
    if NAME in env:
        value = env[NAME].strip()
    elif sys.platform == 'darwin' and not env.get('CI') and not env.get('GITHUB_ACTIONS'):
        result = subprocess.run(
            ['/usr/bin/security', 'find-generic-password', '-a', 'Jellume',
             '-s', KEYCHAIN, '-w'], capture_output=True, text=True, timeout=20)
        if result.returncode not in (0, 44):
            raise SystemExit('Cannot read the TMDB build credential from Keychain.')
        value = result.stdout.strip() if result.returncode == 0 else ''
    else:
        value = ''
    if value and (len(value) > 8192 or not re.fullmatch(r'[A-Za-z0-9._~+/=-]+', value)):
        raise SystemExit('Invalid TMDB read token. Check the build secret.')
    return value


def build(args):
    if len(args) < 2 or args[0] != 'build' or args[1] not in ('apk', 'appbundle', 'ios', 'ipa', 'tvos'):
        raise SystemExit('Expected build apk, appbundle, ios, ipa or tvos with Flutter build options.')
    if any(NAME in arg for arg in args):
        raise SystemExit('Use the environment or Keychain for TMDB access.')
    cmd = ['flutter-tvos' if args[1] == 'tvos' else 'flutter', *args]
    env = dict(os.environ)
    value = credential(env)
    env.pop(NAME, None)
    if not value:
        print('No bundled TMDB access. Personal tokens remain available.', flush=True)
        return subprocess.call(cmd, env=env)
    # The value must never appear in the wrapper command or in published
    # workflow logs. Generated build caches and the binary are sensitive.
    with tempfile.TemporaryDirectory(prefix='jellume-build-') as temp:
        path = Path(temp) / 'defines.json'
        with path.open('x', encoding='utf-8') as out:
            os.chmod(path, 0o600)
            json.dump({NAME: value}, out)
        encoded = base64.b64encode(f'{NAME}={value}'.encode()).decode()
        print('Using TMDB read access for this build.', flush=True)
        with subprocess.Popen([*cmd, '--dart-define-from-file=' + str(path)],
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              env=env, text=True, errors='replace') as process:
            for line in process.stdout:
                print(line.replace(value, '***').replace(encoded.rstrip('='), '***'),
                      end='', flush=True)
            return process.wait()


if __name__ == '__main__':
    sys.exit(build(sys.argv[1:]))
