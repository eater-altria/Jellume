#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir=.tmp/fixture/truehd
mkdir -p "$dir"
ffmpeg -loglevel error -y -f lavfi -i 'color=size=160x90:rate=24' \
  -f lavfi -i 'sine=frequency=440:sample_rate=48000' -t 20 \
  -map 0:v -map 1:a -map 1:a -c:v libx264 -g 24 \
  -c:a:0 truehd -strict experimental -ac:a:0 6 -c:a:1 ac3 \
  -metadata:s:a:0 language=jpn -metadata:s:a:1 language=jpn "$dir/sample.mkv"
ffmpeg -loglevel error -y -i "$dir/sample.mkv" -map 0:v -map 0:a:0 \
  -c:v copy -c:a aac -ac 2 -hls_time 2 -hls_list_size 0 \
  -hls_segment_type mpegts -hls_segment_filename "$dir/seg%d.ts" "$dir/master.m3u8"
