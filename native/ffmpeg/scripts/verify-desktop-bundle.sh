#!/usr/bin/env bash
# CI proof for the bundled desktop FFmpeg (N2): run the ffmpeg /
# ffprobe that actually shipped inside the built app bundle, with a
# clean environment (no PATH/LD_LIBRARY_PATH help, so a system
# FFmpeg can never masquerade as the bundle), encode a synthetic
# clip with the platform's required encoder, and ffprobe-verify it.
#
# Usage:
#   verify-desktop-bundle.sh <bundle-ffmpeg-dir> <encoder> [codec]
#     linux:   verify-desktop-bundle.sh .../bundle/ffmpeg libopenh264 h264
#     windows: verify-desktop-bundle.sh .../Release/ffmpeg libopenh264 h264
#     macos:   verify-desktop-bundle.sh .../Resources/ffmpeg h264_videotoolbox h264
#
# This proves the bundled binaries execute and encode on the CI
# runner. It does not prove a real desktop device, GPU hardware
# encode on Windows (MF/NVENC/QSV/AMF trial results are recorded
# separately by probe-encoders.sh and stay NOT PROVEN on GPU-less
# runners), or a signed/notarized release.
set -euo pipefail

DIR="${1:?bundle ffmpeg dir}"
ENCODER="${2:?required encoder}"
CODEC="${3:-h264}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -d "$DIR" ]] || { echo "ERROR: bundle dir $DIR missing" >&2; exit 1; }
DIR="$(cd "$DIR" && pwd)"
EXE_SUFFIX=""
[[ -f "$DIR/ffmpeg.exe" ]] && EXE_SUFFIX=".exe"
FFMPEG="$DIR/ffmpeg$EXE_SUFFIX"
FFPROBE="$DIR/ffprobe$EXE_SUFFIX"
for f in "$FFMPEG" "$FFPROBE" "$DIR/LICENCE_NOTICES.md" \
         "$DIR/tongcut-ffmpeg-build-info.txt" "$DIR/BUNDLED_FFMPEG.txt"; do
  [[ -f "$f" ]] || { echo "ERROR: bundled file missing: $f" >&2; exit 1; }
done

# Clean environment: absolute bundled paths only.
run_clean() { env -i PATH=/usr/bin:/bin HOME="${TMPDIR:-/tmp}" "$@"; }

echo "== bundled ffmpeg/ffprobe (clean env) =="
run_clean "$FFMPEG" -hide_banner -version | head -2
run_clean "$FFPROBE" -hide_banner -version | head -1
run_clean "$FFMPEG" -hide_banner -buildconf > /tmp/tongcut-bundle-buildconf.txt
"$SCRIPT_DIR/check-no-gpl.sh" --buildconf /tmp/tongcut-bundle-buildconf.txt
grep -E '^(platform|ffmpeg_version|licence)=' "$DIR/BUNDLED_FFMPEG.txt"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
echo "== synthetic encode with $ENCODER =="
run_clean "$FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i testsrc2=size=320x240:rate=30:duration=1 \
  -f lavfi -i sine=frequency=440:sample_rate=48000:duration=1 \
  -c:v "$ENCODER" -pix_fmt yuv420p -c:a aac -shortest \
  "$WORK/bundle-proof.mp4"
[[ -s "$WORK/bundle-proof.mp4" ]] || { echo "ERROR: proof file empty" >&2; exit 1; }

echo "== ffprobe verify =="
PROBE="$(run_clean "$FFPROBE" -v error -show_format -show_streams \
         -of default=noprint_wrappers=1 "$WORK/bundle-proof.mp4")"
echo "$PROBE"
grep -qx "codec_name=$CODEC" <<<"$PROBE" || {
  echo "ERROR: expected video codec $CODEC" >&2; exit 1; }
grep -qx "codec_name=aac" <<<"$PROBE" || {
  echo "ERROR: expected aac audio stream" >&2; exit 1; }
grep -qx "width=320" <<<"$PROBE" && grep -qx "height=240" <<<"$PROBE" || {
  echo "ERROR: expected 320x240" >&2; exit 1; }
DURATION="$(grep -E '^duration=' <<<"$PROBE" | tail -1 | cut -d= -f2)"
awk -v d="$DURATION" 'BEGIN { exit !(d > 0.8 && d < 1.3) }' || {
  echo "ERROR: unexpected duration $DURATION" >&2; exit 1; }
echo "OK bundled desktop FFmpeg proof: encoder=$ENCODER codec=$CODEC duration=${DURATION}s dir=$DIR"
