import base64
import http.client
import json
import os
import subprocess
import time
from urllib.parse import quote

import smbclient

HOST = '127.0.0.1'
SHARE = r'\\127.0.0.1\Media'
AUTH = 'Basic ' + base64.b64encode(b'fixture:fixture-pass').decode()
FILM = '影片 中文/Film.2024.mp4'


def dav(method, path, status, auth=AUTH, **headers):
    client = http.client.HTTPConnection(HOST, 5268, timeout=10)
    try:
        client.request(method, '/dav/' + quote(path), headers=dict(headers, Authorization=auth))
        response = client.getresponse()
        assert response.status == status, (method, path, response.status, status)
        return response.read()
    finally:
        client.close()


def smb(path):
    return SHARE + '\\' + path.replace('/', '\\')


def check_bandwidth():
    path = 'bandwidth/Pattern.2026.mp4'
    size = smbclient.stat(smb(path), port=5445).st_size
    assert 800_000_000 < size < 825_000_000, size
    # Compare the complete file without a second copy on disk or in memory.
    with smbclient.open_file(smb(path), mode='rb', port=5445) as stream:
        client = http.client.HTTPConnection(HOST, 5268, timeout=30)
        try:
            client.request('GET', '/dav/' + path, headers={'Authorization': AUTH})
            response = client.getresponse()
            assert response.status == 200 and response.length == size, response.status
            offset = 0
            while offset < size:
                chunk = response.read(min(1024 * 1024, size - offset))
                assert chunk and stream.read(len(chunk)) == chunk, offset
                if offset == 0:
                    assert 0 < chunk.find(b'moov') < chunk.find(b'mdat'), 'faststart'
                offset += len(chunk)
            assert not stream.read(1)
        finally:
            client.close()
    print('WebDAV and SMB bandwidth file identical:', size, 'bytes')


def check():
    for attempt in range(30):
        try:
            dav('PROPFIND', '', 207, Depth='1')
            session = smbclient.register_session(HOST, username='fixture',
                                                 password='fixture-pass', port=5445)
            break
        except OSError:
            if attempt == 29:
                raise
            time.sleep(0.5)
    print('SMB dialect', hex(session.connection.dialect))
    entries = smbclient.listdir(SHARE, port=5445)
    assert {'影片 中文', 'empty', 'denied', '剧集', 'edge'} <= set(entries)
    assert smbclient.listdir(smb('empty'), port=5445) == []
    dav('PROPFIND', '', 401, auth='', Depth='1')
    dav('PROPFIND', 'denied/', 403, Depth='1')
    dav('PUT', 'probe', 403)
    for operation in (lambda: smbclient.listdir(smb('denied'), port=5445),
                      lambda: smbclient.mkdir(smb('probe'), port=5445)):
        try:
            operation()
        except OSError as error:
            assert error.ntstatus == 0xc0000022, error
        else:
            raise RuntimeError('SMB permission check failed')
    assert b'Film.2024.mp4' in dav('PROPFIND', '影片 中文/', 207, Depth='1')
    for path in (FILM, FILM[:-4] + '.zh.srt', 'edge/zero.bin', 'edge/中文 #100% + &.bin'):
        content = dav('GET', path, 200)
        with smbclient.open_file(smb(path), mode='rb', port=5445) as stream:
            assert stream.read() == content, path
        if path == FILM:
            assert dav('GET', path, 206, Range='bytes=65530-65542') == content[65530:65543]
            info = subprocess.check_output([
                'ffprobe', '-v', 'error', '-show_entries', 'stream=codec_name',
                '-of', 'json', 'pipe:0'], input=content)
            assert {s['codec_name'] for s in json.loads(info)['streams']} == {
                'h264', 'aac', 'mov_text'}
            subprocess.run(['ffmpeg', '-v', 'error', '-xerror', '-i', 'pipe:0',
                            '-f', 'null', '-'], input=content, check=True)
    if 'bandwidth' in entries or os.getenv('HIGH_BITRATE') == '1':
        check_bandwidth()
    if 'many' in entries:
        assert len(smbclient.listdir(smb('many'), port=5445)) == 10000
        assert dav('PROPFIND', 'many/', 207, Depth='1').count(b'.bin</') >= 10000
        with smbclient.open_file(smb('large.bin'), mode='rb', port=5445) as stream:
            stream.seek(2**32)
            assert stream.read(3) == dav('GET', 'large.bin', 206, Range='bytes=4294967296-') == b'end'
        print('10k entries and 4 GiB offset OK')
    print('WebDAV and SMB read-only checks, matching media and A/V decode OK')


if __name__ == '__main__':
    check()
