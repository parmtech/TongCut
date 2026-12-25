#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
ffmpeg -version
# NOTE: system ffmpeg here is GPL (--enable-gpl, libx264). This smoke validates the
# filtergraph (crop+eq) + mux/probe only. TongCut LGPL build must use HW/libopenh264.
ffmpeg -hide_banner -y -f lavfi -i testsrc2=size=1280x720:rate=30:duration=2 \
  -f lavfi -i sine=frequency=440:duration=2 \
  -vf "crop=960:540:160:90,eq=brightness=0.05:contrast=1.10:saturation=1.20,format=yuv420p" \
  -c:v libx264 -preset veryfast -crf 20 -c:a aac -b:a 128k -shortest smoke.mp4
ffprobe -hide_banner -show_format -show_streams smoke.mp4
sha256sum smoke.mp4
