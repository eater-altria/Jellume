"""Build a synthetic HDR10 remux and verify its fMP4 segments for the AVPlayer test."""
import argparse
import json
from pathlib import Path
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--uhd", action="store_true", help="build the 4K high-bitrate fixture")
uhd = parser.parse_args().uhd
root = Path(__file__).resolve().parents[1] / ".tmp" / "fixture" / ("tvos-uhd" if uhd else "tvos")
root.mkdir(parents=True, exist_ok=True)


def ffmpeg(*args):
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *args],
                   cwd=root, check=True)


def probe(name):
    output = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0", "-read_intervals", "%+#4",
        "-show_streams", "-show_frames", "-of", "json", name,
    ], cwd=root)
    return json.loads(output)


size = "3840x2160" if uhd else "640x360"
bitrate = ["-b:v", "71M", "-minrate", "71M", "-maxrate", "71M", "-bufsize", "71M"] if uhd else []
ffmpeg("-f", "lavfi", "-i", f"testsrc2=size={size}:rate=24000/1001",
       "-f", "lavfi", "-i", "anullsrc=channel_layout=5.1:sample_rate=48000",
       "-t", "10", *bitrate, "-pix_fmt", "yuv420p10le", "-c:v", "libx265", "-preset", "ultrafast",
       "-color_primaries", "bt2020", "-color_trc", "smpte2084", "-colorspace", "bt2020nc",
       "-x265-params", "log-level=error:pools=2:keyint=48:min-keyint=48:scenecut=0:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:"
       "master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1):"
       "max-cll=1000,400:repeat-headers=1", "-c:a", "ac3", "hdr10.mkv")
ffmpeg("-i", "hdr10.mkv", "-map", "0:v:0", "-map", "0:a:0", "-c", "copy", "-tag:v", "hvc1",
       "-f", "hls", "-hls_time", "2", "-hls_playlist_type", "vod", "-hls_segment_type", "fmp4",
       "-hls_fmp4_init_filename", "init.mp4", "-hls_segment_filename", "seg%03d.m4s",
       "-master_pl_name", "master.m3u8", "video.m3u8")

master = root / "master.m3u8"
manifest = master.read_text()
# Some FFmpeg versions omit VIDEO-RANGE from their master playlist.
output = probe("video.m3u8")
video = output["streams"][0]
for key, expected in {"codec_name": "hevc", "profile": "Main 10", "codec_tag_string": "hvc1",
                      "color_primaries": "bt2020", "color_transfer": "smpte2084",
                      "color_space": "bt2020nc", "r_frame_rate": "24000/1001"}.items():
    if video.get(key) != expected:
        raise RuntimeError(f"{key}: expected {expected}, found {video.get(key)}")
if uhd:
    info = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-show_format",
                                               "-of", "json", "hdr10.mkv"], cwd=root))
    bps = int(info["format"]["bit_rate"])
    if video["width"] != 3840 or video["height"] != 2160 or bps < 60_000_000:
        raise RuntimeError(f"Expected a high-bitrate UHD fixture, got {bps} bps")
    print(f"UHD fixture bitrate: {bps / 1_000_000:.2f} Mbps")
metadata = {side["side_data_type"] for frame in output["frames"]
            for side in frame.get("side_data_list", [])}
if not {"Mastering display metadata", "Content light level metadata"} <= metadata:
    raise RuntimeError("Remux lost the HDR10 static metadata")
if "CODECS=" not in manifest:
    # Both fixtures are single-layer Main 10. Read the RFC 6381 components
    # from the generated hvcC record since x265 selects a level for each size.
    init = (root / "init.mp4").read_bytes()
    offset = init.index(b"hvcC") + 4
    record = init[offset:offset + 13]
    if record[0] != 1 or record[1] & 0xdf != 2:
        raise RuntimeError("Unexpected HEVC profile")
    compatibility = int(f"{int.from_bytes(record[2:6], 'big'):032b}"[::-1], 2)
    tier = "H" if record[1] & 0x20 else "L"
    constraints = "".join(f".{byte:02X}" for byte in record[6:12].rstrip(bytes([0])))
    codec = f"hvc1.2.{compatibility:X}.{tier}{record[12]}{constraints}"
    manifest = manifest.replace("#EXT-X-STREAM-INF:", f'#EXT-X-STREAM-INF:CODECS="{codec},ac-3",')
if "VIDEO-RANGE=" not in manifest:
    manifest = manifest.replace("#EXT-X-STREAM-INF:", "#EXT-X-STREAM-INF:VIDEO-RANGE=PQ,")
if "FRAME-RATE=" not in manifest:
    manifest = manifest.replace("#EXT-X-STREAM-INF:", "#EXT-X-STREAM-INF:FRAME-RATE=23.976,")
master.write_text(manifest)
if 'VIDEO-RANGE=PQ' not in manifest or '#EXT-X-MAP:URI="init.mp4"' not in (root / "video.m3u8").read_text():
    raise RuntimeError("Invalid HDR10 fMP4 HLS playlist")
# A separate SDR control exercises the same AVPlayerLayer on simulators
# whose VideoToolbox/HDMI capability probes reject the HDR-only master.
ffmpeg("-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24",
       "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
       "-t", "10", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "ultrafast",
       "-g", "48", "-c:a", "aac", "-f", "hls", "-hls_time", "2", "-hls_playlist_type", "vod",
       "-hls_segment_type", "fmp4", "-hls_fmp4_init_filename", "avc-init.mp4",
       "-hls_segment_filename", "avc%03d.m4s", "control.m3u8")
print("Verified HDR10 HEVC stream copy, PQ/BT.2020, mastering display and content light metadata.")
