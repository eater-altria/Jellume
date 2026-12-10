"""Generate a synthetic MKV with embedded PGS bitmap and SRT text subtitles."""
from pathlib import Path
import struct
import subprocess


def _segment(pts_sec: float, seg_type: int, payload: bytes) -> bytes:
    pts = int(round(pts_sec * 90000))
    return b'PG' + struct.pack('>IIBH', pts, 0, seg_type, len(payload)) + payload


def _build_pgs_sup(path: Path, duration_sec: int = 30) -> None:
    w, h = 1920, 1080
    obj_w, obj_h = 400, 80
    x, y = 760, 880

    wds = struct.pack('>BBHHHH', 1, 0, x, y, obj_w, obj_h)
    pds = (
        struct.pack('>BB', 0, 0)
        + struct.pack('>BBBBB', 0, 16, 128, 128, 0)
        + struct.pack('>BBBBB', 1, 235, 128, 128, 255)
    )
    line = bytes([0x00, 0xC0 | ((obj_w >> 8) & 0x3F), obj_w & 0xFF, 0x01, 0x00, 0x00])
    rle = line * obj_h
    ods = (
        struct.pack('>HBB', 0, 0, 0xC0)
        + (4 + len(rle)).to_bytes(3, 'big')
        + struct.pack('>HH', obj_w, obj_h)
        + rle
    )

    chunks = []
    # Emit an epoch-start display set every second so seeking or late track
    # selection always hits a fresh PGS bitmap within one second.
    for sec in range(duration_sec):
        t = 0.2 if sec == 0 else float(sec)
        pcs = struct.pack(
            '>HHBHBBBBHBBHH',
            w,
            h,
            0x10,
            sec,
            0x80,
            0x00,
            0x00,
            1,
            0,
            0,
            0x00,
            x,
            y,
        )
        chunks.extend([
            _segment(t, 0x16, pcs),
            _segment(t, 0x17, wds),
            _segment(t, 0x14, pds),
            _segment(t, 0x15, ods),
            _segment(t, 0x80, b''),
        ])
    path.write_bytes(b''.join(chunks))


def main() -> None:
    out = Path(__file__).resolve().parents[1] / '.tmp' / 'fixture' / 'pgs'
    out.mkdir(parents=True, exist_ok=True)
    sup = out / 'chinese.sup'
    srt = out / 'english.srt'
    mkv = out / 'sample.mkv'

    _build_pgs_sup(sup, duration_sec=30)
    srt.write_text(
        ''.join(
            f'{i + 1}\n00:00:{i:02},000 --> 00:00:{i:02},950\nSYNTHETIC SRT CAPTION\n\n'
            for i in range(30)
        ),
        encoding='utf-8',
    )

    subprocess.run(
        [
            'ffmpeg', '-y', '-loglevel', 'error',
            '-f', 'lavfi', '-i', 'color=c=black:s=1920x1080:r=24:d=30',
            '-f', 'lavfi', '-i', 'anullsrc=r=48000:cl=stereo:d=30',
            '-i', str(sup),
            '-i', str(srt),
            '-map', '0:v:0',
            '-map', '1:a:0',
            '-map', '2:s:0',
            '-map', '3:s:0',
            '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-preset', 'ultrafast', '-tune', 'stillimage',
            '-c:a', 'aac',
            '-c:s:0', 'copy',
            '-c:s:1', 'subrip',
            '-metadata:s:s:0', 'language=chi',
            '-metadata:s:s:0', 'title=Chinese Simplified (PGSSUB)',
            '-disposition:s:0', 'default',
            '-metadata:s:s:1', 'language=eng',
            '-metadata:s:s:1', 'title=English (SRT)',
            '-disposition:s:1', '0',
            str(mkv),
        ],
        check=True,
    )
    print(f'Synthetic PGS fixture prepared at {mkv}')


if __name__ == '__main__':
    main()
