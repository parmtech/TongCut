#!/usr/bin/env bash
# TongCut S12+S13 real-FFmpeg smoke: applies package-generated chains
# (tool/print_smoke_chains.dart) to lavfi sources and probes outputs.
# Usage: bash tool/ffmpeg_smoke.sh [output-dir]   (default: ../../smoke)
set -euo pipefail

PKG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-$PKG_DIR/../../smoke}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
DART="${DART:-$HOME/workspace/tools/dart-sdk/bin/dart}"
LOG="$OUT_DIR/ffmpeg-smoke.log"
: > "$LOG"

cd "$PKG_DIR"
mapfile -t CHAINS < <("$DART" run tool/print_smoke_chains.dart \
  "$PKG_DIR/test/fixtures/identity2.cube")
echo "chains generated: ${#CHAINS[@]}" | tee -a "$LOG"
printf '%s\n' "${CHAINS[@]}" | tee -a "$LOG"
[ "${#CHAINS[@]}" -eq 6 ]

run() {
  echo "+ $*" | tee -a "$LOG"
  "$@" >> "$LOG" 2>&1
}

probe() {
  echo "== ffprobe $1" | tee -a "$LOG"
  ffprobe -v error -select_streams v:0 \
    -show_entries stream=codec_name,width,height,pix_fmt,nb_frames \
    -show_entries format=duration,size \
    -of default=noprint_wrappers=1 "$1" | tee -a "$LOG"
  [ -s "$1" ]
}

# 1) eq/curves/etc grade on testsrc2 + chromakey/despill green screen
#    with a red box, composited over the graded background.
run ffmpeg -y -hide_banner \
  -f lavfi -i "testsrc2=size=320x180:rate=10:duration=1" \
  -f lavfi -i "color=c=0x00FF00:size=320x180:rate=10:duration=1" \
  -filter_complex \
  "[0:v]${CHAINS[0]}[bg];[1:v]drawbox=x=100:y=50:w=120:h=80:color=red:t=fill,${CHAINS[1]}[fg];[bg][fg]overlay=0:0:format=auto[out]" \
  -map "[out]" -c:v libx264 -pix_fmt yuv420p "$OUT_DIR/grade_chromakey.mp4"
probe "$OUT_DIR/grade_chromakey.mp4"

# 2) Feathered circle mask (geq alpha) over a solid background.
run ffmpeg -y -hide_banner \
  -f lavfi -i "color=c=blue:size=320x180:rate=10:duration=1" \
  -f lavfi -i "testsrc2=size=320x180:rate=10:duration=1" \
  -filter_complex "[1:v]${CHAINS[2]}[fg];[0:v][fg]overlay=0:0:format=auto[out]" \
  -map "[out]" -c:v libx264 -pix_fmt yuv420p "$OUT_DIR/mask_circle.mp4"
probe "$OUT_DIR/mask_circle.mp4"

# 3) lut3d with the identity .cube fixture.
run ffmpeg -y -hide_banner \
  -f lavfi -i "testsrc2=size=320x180:rate=10:duration=1" \
  -vf "${CHAINS[3]}" \
  -c:v libx264 -pix_fmt yuv420p "$OUT_DIR/lut_identity.mp4"
probe "$OUT_DIR/lut_identity.mp4"

# 4) Blend mode (multiply, opacity 0.8).
run ffmpeg -y -hide_banner \
  -f lavfi -i "color=c=0xCC8844:size=320x180:rate=10:duration=1" \
  -f lavfi -i "testsrc2=size=320x180:rate=10:duration=1" \
  -filter_complex "[0:v]format=gbrp[top];[1:v]format=gbrp[bottom];${CHAINS[4]}" \
  -map "[out]" -c:v libx264 -pix_fmt yuv420p "$OUT_DIR/blend_multiply.mp4"
probe "$OUT_DIR/blend_multiply.mp4"

# 5) PiP: scaled, rounded-corner, 0.9 opacity, bottom-right.
run ffmpeg -y -hide_banner \
  -f lavfi -i "testsrc2=size=320x180:rate=10:duration=1" \
  -f lavfi -i "color=c=orange:size=160x90:rate=10:duration=1" \
  -filter_complex "[0:v]null[bg];[1:v]null[fg];${CHAINS[5]}" \
  -map "[out]" -c:v libx264 -pix_fmt yuv420p "$OUT_DIR/pip.mp4"
probe "$OUT_DIR/pip.mp4"

# One still frame from the main grade+key output for eyeballing.
run ffmpeg -y -hide_banner -i "$OUT_DIR/grade_chromakey.mp4" \
  -frames:v 1 "$OUT_DIR/grade_chromakey.png"
probe "$OUT_DIR/grade_chromakey.png"

echo "SMOKE PASS: 5 videos + 1 png in $OUT_DIR" | tee -a "$LOG"
ls -l "$OUT_DIR" | tee -a "$LOG"
