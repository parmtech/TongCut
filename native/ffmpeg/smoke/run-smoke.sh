#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
FFMPEG="${FFMPEG:-ffmpeg}"; FFPROBE="${FFPROBE:-ffprobe}"
"$FFMPEG" -version | head -1
# LGPL-clean smoke: VP9+Opus WebM (libvpx/libopus, BSD) -- never libx264.
# For the full per-codec proof use
# packages/tongcut_export/tool/integration_export.dart.
"$FFMPEG" -hide_banner -y -f lavfi -i testsrc2=size=1280x720:rate=30:duration=2 \
  -f lavfi -i sine=frequency=440:duration=2 \
  -vf "crop=960:540:160:90,colorbalance=rs=0.05:gs=0.02:bs=-0.02,format=yuv420p" \
  -c:v libvpx-vp9 -b:v 2M -c:a libopus -b:a 128k -shortest smoke.webm
"$FFPROBE" -hide_banner -show_format -show_streams smoke.webm
sha256sum smoke.webm 2>/dev/null || shasum -a 256 smoke.webm
