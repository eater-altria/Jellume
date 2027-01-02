import base64
from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import build_with_tmdb as build


class TokenTests(unittest.TestCase):
    def test_ci_and_explicit_opt_out_never_read_keychain(self):
        with patch.object(build.sys, 'platform', 'darwin'), patch.object(build.subprocess, 'run') as run:
            for env in [{'CI': 'true'}, {'GITHUB_ACTIONS': 'true'}, {build.NAME: ''}]:
                self.assertEqual(build.credential(env), '')
            run.assert_not_called()

    def test_keychain_is_optional_and_environment_has_priority(self):
        with patch.object(build.sys, 'platform', 'darwin'), patch.object(build.subprocess, 'run') as run:
            run.return_value = subprocess.CompletedProcess([], 44)
            self.assertEqual(build.credential({}), '')
            run.return_value = subprocess.CompletedProcess([], 0, 'placeholder.local\n')
            self.assertEqual(build.credential({}), 'placeholder.local')
            self.assertEqual(build.credential({build.NAME: '  override  '}), 'override')
            self.assertEqual(run.call_count, 2)
            run.return_value = subprocess.CompletedProcess([], 1)
            with self.assertRaises(SystemExit):
                build.credential({})

    def test_invalid_input_never_appears_in_errors(self):
        for value in ['invalid credential', 'bad\nvalue', 'x' * 8193]:
            with self.assertRaises(SystemExit) as exc:
                build.credential({build.NAME: value})
            self.assertNotIn(value, str(exc.exception))
        for args in [['run'], ['build', 'apk', '--dart-define=' + build.NAME + '=placeholder']]:
            with self.assertRaises(SystemExit):
                build.build(args)

    def test_no_credential_preserves_plain_build(self):
        with patch.dict(os.environ, {build.NAME: ''}), patch.object(build.subprocess, 'call', return_value=0) as call:
            with redirect_stdout(io.StringIO()):
                self.assertEqual(build.build(['build', 'ios', '--release']), 0)
            self.assertEqual(call.call_args.args[0], ['flutter', 'build', 'ios', '--release'])
            self.assertNotIn(build.NAME, call.call_args.kwargs['env'])

    def test_define_is_private_temporary_and_redacted_on_failure(self):
        token = 'placeholder.secret.value'
        encoded = base64.b64encode(f'{build.NAME}={token}'.encode()).decode()
        with tempfile.TemporaryDirectory() as work:
            script = Path(work) / 'flutter'
            script.write_text("""#!/usr/bin/env python3
import base64, json, os, pathlib, stat, sys
key = 'TMDB_READ_ACCESS_TOKEN'
assert key not in os.environ
file = pathlib.Path(sys.argv[-1].split('=', 1)[1])
assert stat.S_IMODE(file.stat().st_mode) == 0o600
value = json.loads(file.read_text())[key]
assert all(value not in arg for arg in sys.argv)
print(file)
print(value)
print(base64.b64encode(f'{key}={value}'.encode()).decode(),file=sys.stderr)
sys.exit(17)
""")
            script.chmod(0o700)
            env = {build.NAME: token, 'PATH': work + os.pathsep + os.environ['PATH']}
            log = io.StringIO()
            with patch.dict(os.environ, env), redirect_stdout(log):
                self.assertEqual(build.build(['build', 'apk', '--release']), 17)
            self.assertNotIn(token, log.getvalue())
            self.assertNotIn(encoded.rstrip('='), log.getvalue())
            path, = [l for l in log.getvalue().splitlines() if l.endswith('defines.json')]
            self.assertFalse(Path(path).parent.exists())


if __name__ == '__main__':
    unittest.main()
