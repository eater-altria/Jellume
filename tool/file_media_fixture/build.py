"""Prepare an isolated, allowlisted Docker context for optional native fixtures."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
SOURCES = (
    'tool/generate_truehd_fixture.sh',
    'tool/generate_tvos_fixture.py',
    'tool/generate_pgs_fixture.py',
    'integration_test/support/dolby_vision_mkv.dart',
)
MEDIA = {
    'truehd/sample.mkv': 'TrueHD.mkv',
    'truehd/dolby-edit.mkv': 'Dolby.mkv',
    'tvos/hdr10.mkv': 'HDR10.mkv',
}


def prepare(work, advanced, uhd=False):
    context = work / 'context'
    context.mkdir()
    for name in ('Dockerfile', 'fixture.py', 'smb.conf'):
        shutil.copyfile(HERE / name, context / name)
    if not advanced and not uhd:
        return context

    # Both generators compute output paths relative to their own source tree.
    for name in SOURCES:
        target = work / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(REPO / name, target)
    env = dict(PATH=os.environ['PATH'], HOME=str(work), TMPDIR=str(work),
               PYTHONNOUSERSITE='1', PYTHONDONTWRITEBYTECODE='1')
    subprocess.run(['bash', 'tool/generate_truehd_fixture.sh'], cwd=work, env=env, check=True)
    subprocess.run(['python3', 'tool/generate_tvos_fixture.py'], cwd=work, env=env, check=True)
    media = dict(MEDIA)
    if uhd:
        subprocess.run(['python3', 'tool/generate_tvos_fixture.py', '--uhd'],
                       cwd=work, env=env, check=True)
        media['tvos-uhd/hdr10.mkv'] = 'UHD.mkv'

    output = context / 'advanced'
    output.mkdir()
    output.chmod(0o755)
    for source, name in media.items():
        target = output / name
        shutil.copyfile(work / '.tmp' / 'fixture' / source, target)
        target.chmod(0o644)
    # Only the staged Dockerfile sees this COPY. Keep the bandwidth layer cached.
    with (context / 'Dockerfile').open('a') as dockerfile:
        dockerfile.write('\nCOPY advanced/ /media/data/advanced/\n')
    return context


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(prefix='jellume-file-fixture-') as directory:
        context = prepare(Path(directory), os.getenv('ADVANCED') == '1',
                          os.getenv('UHD') == '1')
        subprocess.run([
            'docker', 'build', '--build-arg', 'HIGH_BITRATE=' + os.getenv('HIGH_BITRATE', '0'),
            '-t', 'jellume-file-fixture:local', str(context),
        ], check=True)
