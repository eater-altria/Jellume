import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path('/media/data')
USER = 'fixture'
PASSWORD = 'fixture-pass'
FILM = ROOT / '影片 中文' / 'Film.2024.mp4'


def generate():
    FILM.parent.mkdir()
    (ROOT / 'empty').mkdir()
    (ROOT / 'denied').mkdir(mode=0o000)
    edge = ROOT / 'edge'
    edge.mkdir()
    (edge / 'zero.bin').touch()
    (edge / '中文 #100% + &.bin').write_bytes(bytes(range(256)) * 256 + b'!')
    subtitle = FILM.with_suffix('.zh.srt')
    subtitle.write_text('1\n00:00:00,000 --> 00:00:08,000\n中文字幕测试 01\n\n'
                        '2\n00:00:08,000 --> 00:01:00,000\n测试信号 440 Hz\n')
    subprocess.run([
        'ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=s=640x360:r=24',
        '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000',
        '-i', str(subtitle), '-t', '60', '-c:v', 'libx264', '-preset', 'veryfast',
        '-crf', '28', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-c:s', 'mov_text',
        '-metadata:s:s:0', 'language=zho', '-movflags', '+faststart', str(FILM)
    ], check=True)
    season = ROOT / '剧集' / 'Example' / 'Season 01'
    season.mkdir(parents=True)
    for episode in ('01', '02'):
        os.link(FILM, season / f'Example.S01E{episode}.mp4')

    # The optional live lookup uses public titles and the same generated test
    # pattern. No movie or episode footage is included.
    sample = ROOT / 'tmdb'
    sample.mkdir()
    for name in ('Interstellar.2014', '星际穿越 (2014) [tmdbid-157336]',
                 'Breaking.Bad.S01E01', 'Breaking.Bad.S01E02'):
        os.link(FILM, sample / f'{name}.mp4')


def bandwidth():
    # Both servers read the same image layer. Never encode at container startup.
    pattern = ROOT / 'bandwidth' / 'Pattern.2026.mp4'
    pattern.parent.mkdir()
    subprocess.run([
        'ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=s=1920x1080:r=24',
        '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000',
        '-t', '180', '-c:v', 'libx264', '-preset', 'veryfast', '-pix_fmt', 'yuv420p',
        '-b:v', '36M', '-minrate', '36M', '-maxrate', '36M', '-bufsize', '36M',
        '-g', '48', '-sc_threshold', '0', '-x264-params', 'nal-hrd=cbr:filler=1',
        '-c:a', 'aac', '-b:a', '128k', '-movflags', '+faststart', str(pattern),
    ], check=True)
    probe = json.loads(subprocess.check_output([
        'ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries',
        'stream=codec_name,width,height,r_frame_rate,duration,bit_rate:packet=pts_time,flags',
        '-of', 'json', str(pattern),
    ]))
    video, = probe['streams']
    assert (video['codec_name'], video['width'], video['height'],
            video['r_frame_rate']) == ('h264', 1920, 1080, '24/1'), video
    assert float(video['duration']) == 180 and abs(int(video['bit_rate']) - 36000000) < 360000, video
    keys = [float(p['pts_time']) for p in probe['packets'] if 'K' in p['flags']]
    assert keys == list(range(0, 180, 2)), keys
    assert subprocess.check_output([
        'ffprobe', '-v', 'error', '-select_streams', 'a:0', '-show_entries',
        'stream=codec_name', '-of', 'csv=p=0', str(pattern),
    ]).strip() == b'aac'
    # Cheap, real directory entries for a concurrent scan. The test metadata
    # client recognizes these synthetic IDs without a connection to TMDB.
    for group in range(20):
        folder = ROOT / 'load' / f'影片 {group:02d}'
        folder.mkdir(parents=True)
        for index in range(20):
            fixture_id = 3000 + group * 20 + index
            os.link(FILM, folder / f'Film {fixture_id} (2024) [tmdbid-{fixture_id}].mp4')


def dav():
    from cheroot.wsgi import Server
    from wsgidav.wsgidav_app import WsgiDAVApp
    from wsgidav.fs_dav_provider import FilesystemProvider
    from wsgidav.dav_error import DAVError

    class Provider(FilesystemProvider):
        def get_resource_inst(self, path, environ):
            if environ['PATH_INFO'].strip('/').split('/')[0] == 'denied':
                raise DAVError(403)
            return super().get_resource_inst(path, environ)

    app = WsgiDAVApp({
        'provider_mapping': {
            '/dav': Provider(str(ROOT), readonly=True),
            '/public': Provider(str(ROOT / 'edge'), readonly=True),
        },
        'simple_dc': {'user_mapping': {
            '/dav': {USER: {'password': PASSWORD}},
            '/public': True,
        }},
        'http_authenticator': {'accept_basic': True, 'accept_digest': False,
                               'default_to_digest': False},
        'dir_browser': {'enable': False},
    })
    Server(('0.0.0.0', 8080), app).start()


if sys.argv[1] == 'generate':
    generate()
elif sys.argv[1] == 'bandwidth':
    bandwidth()
else:
    if os.getenv('STRESS') == '1':
        many = ROOT / 'many'
        many.mkdir(exist_ok=True)
        for index in range(10000):
            (many / f'{index:05}.bin').touch()
        with (ROOT / 'large.bin').open('wb') as stream:
            stream.seek(2**32)
            stream.write(b'end')
    if sys.argv[1] == 'smb':
        subprocess.run(['smbpasswd', '-s', '-a', USER], check=True,
                       input=(PASSWORD + '\n') * 2, text=True)
        os.execvp('smbd', ['smbd', '-F', '--no-process-group', '--debug-stdout'])
    elif sys.argv[1] == 'dav':
        import pwd
        account = pwd.getpwnam(USER)
        os.setgroups([])
        os.setgid(account.pw_gid)
        os.setuid(account.pw_uid)
        dav()
