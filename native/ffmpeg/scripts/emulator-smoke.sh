#!/usr/bin/env bash
# Android emulator smoke for the bundled FFmpeg (J2). Assumes an
# emulator/device is already running and reachable by adb (CI uses
# reactivecircus/android-emulator-runner). This is emulator proof,
# NOT real-device proof -- docs/DEVICE_MATRIX.md stays honest.
#
# Usage: emulator-smoke.sh <apk> [abi]   (abi default x86_64)
#
# Proves, on the emulator:
#   1. The APK installs and the app launches without crashing.
#   2. libffmpeg.so/libffprobe.so + LGPL libraries were extracted to
#      the native library directory.
#   3. The bundled ffmpeg runs (version/buildconf LGPL, MediaCodec
#      encoders present), generates a synthetic clip, transcodes it
#      with a filter to H.264/AAC MP4 (the export shape), and the
#      bundled ffprobe verifies the result.
#   4. K2 external deps: drawtext/subtitles filters and the
#      libmp3lame/libopus/libopenh264/libkvazaar/libvpx-vp9/
#      libsvtav1 encoders are present; text (Latin + Gurmukhi) is
#      burned in with drawtext + the bundled OFL font extracted
#      from the APK, the frame is verified non-blank, and MP3 +
#      software-encoder trial encodes are ffprobe-verified.
set -euo pipefail
# Exact failure point in the log/annotation, never a bare exit.
trap 'echo "SMOKE_FAIL line $LINENO: $BASH_COMMAND" >&2' ERR

APK="${1:?usage: emulator-smoke.sh <apk> [abi]}"
ABI="${2:-x86_64}"
PKG="au.parmtech.tongcut"

adb wait-for-device
echo "== install $APK"
adb install -r "$APK"

echo "== launch $PKG"
adb shell am start -W -n "$PKG/.MainActivity" | tee /tmp/tc-launch.log
sleep 5
PID="$(adb shell pidof "$PKG" | tr -d '\r' || true)"
[[ -n "$PID" ]] || {
  echo "FAIL: app not running after launch" >&2
  adb logcat -d | tail -50 >&2 || true
  exit 1
}
echo "app pid=$PID"

# Native library directory: sibling of base.apk under lib/<abi>.
APK_PATH="$(adb shell pm path "$PKG" | head -1 | sed 's/package://' | tr -d '\r')"
LIB_DIR="$(dirname "$APK_PATH")/lib/$ABI"
echo "nativeLibraryDir=$LIB_DIR"
adb shell "ls -la $LIB_DIR" | tee /tmp/tc-libs.log
for lib in libffmpeg.so libffprobe.so libavcodec.so libavformat.so \
           libavfilter.so libavdevice.so libavutil.so libswscale.so \
           libswresample.so libass.so libfreetype.so libfribidi.so \
           libharfbuzz.so libmp3lame.so libopus.so libopenh264.so \
           libkvazaar.so libvpx.so libSvtAv1Enc.so libc++_shared.so; do
  grep -q "$lib" /tmp/tc-libs.log || {
    echo "FAIL: $lib not extracted to $LIB_DIR" >&2; exit 1; }
done

shell_quote() {
  # POSIX single-quote: ' -> '\'' (close, escaped quote, reopen).
  # Pure-bash replacement; a sed version silently produced '''
  # and split drawtext text at its space (exact CI evidence).
  local s="$1"
  s=${s//\'/\'\\\'\'}
  printf "'%s'" "$s"
}
run_bundled() {
  # run-as: execute as the app user, exactly like the Dart gateway.
  # NOT `env LD_LIBRARY_PATH=... "$LIB_DIR/libffmpeg.so"`: the
  # nativeLibraryDir path contains '=' (Android's
  # /data/app/~~<random>==/<pkg>-<random>==/lib/<abi>), so toybox
  # env parses the binary path itself as a NAME=VALUE assignment
  # and tries to exec the next argument (-hide_banner). That is
  # the exact smoke failure the unmasked CI exposed. Build the
  # command with POSIX single-quoting and transport it base64 so
  # adb shell re-parsing cannot mangle arguments (drawtext text
  # with spaces/quotes/Gurmukhi included).
  local bin="$1"; shift
  local cmd="LD_LIBRARY_PATH=$(shell_quote "$LIB_DIR") exec $(shell_quote "$LIB_DIR/$bin")"
  local a
  for a in "$@"; do cmd+=" $(shell_quote "$a")"; done
  local b64
  b64="$(printf %s "$cmd" | base64 | tr -d '\n')"
  adb shell "run-as $PKG sh -c 'echo $b64 | base64 -d | sh'"
}

echo "== bundled ffmpeg version/buildconf/encoders"
run_bundled libffmpeg.so -hide_banner -version | tee /tmp/tc-version.log
grep -q "ffmpeg version" /tmp/tc-version.log
run_bundled libffmpeg.so -hide_banner -buildconf | tee /tmp/tc-buildconf.log
grep -q -- "--disable-gpl" /tmp/tc-buildconf.log
grep -q -- "--disable-nonfree" /tmp/tc-buildconf.log
if grep -qE -- "--enable-(gpl|libx264|libx265)" /tmp/tc-buildconf.log; then
  echo "FAIL: GPL component in bundled buildconf" >&2; exit 1
fi
run_bundled libffmpeg.so -hide_banner -encoders | tee /tmp/tc-encoders.log
grep -q "h264_mediacodec" /tmp/tc-encoders.log
grep -qw "aac" /tmp/tc-encoders.log
for enc in libmp3lame libopus libopenh264 libkvazaar libvpx-vp9 libsvtav1; do
  grep -qw "$enc" /tmp/tc-encoders.log || {
    echo "FAIL: encoder $enc missing from bundled build" >&2; exit 1; }
done
run_bundled libffmpeg.so -hide_banner -filters | tee /tmp/tc-filters.log
for filter in drawtext subtitles ass; do
  grep -qw "$filter" /tmp/tc-filters.log || {
    echo "FAIL: filter $filter missing from bundled build" >&2; exit 1; }
done

echo "== synthetic clip + filtered export (bundled ffmpeg only)"
adb shell run-as "$PKG" mkdir -p files/imports files/exports
# Mirror the product encoder policy: h264_mediacodec first, and
# if it is listed but broken on this emulator, fall back to the
# bundled LGPL libopenh264 and say so loudly (never silently).
# Exit 0 is not proof: h264_mediacodec on this emulator exits 0
# while writing an audio-only MP4 (3,275-byte sample, AAC only,
# exact unmasked-CI evidence 2027-01-01). Require a probed
# video stream before accepting an encode.
has_video() {
  run_bundled libffprobe.so -v error -show_streams -of csv "$1" \
    | grep -q video
}
SMOKE_ENC=h264_mediacodec
if ! run_bundled libffmpeg.so -y -v error \
  -f lavfi -i "testsrc2=size=320x240:rate=30:duration=2" \
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=2" \
  -c:v h264_mediacodec -b:v 800k -pix_fmt yuv420p \
  -c:a aac -shortest files/imports/smoke-sample.mp4 \
  || ! has_video files/imports/smoke-sample.mp4; then
  echo "SMOKE_ENCODER_FALLBACK h264_mediacodec failed/no-video, retrying libopenh264" >&2
  SMOKE_ENC=libopenh264
  run_bundled libffmpeg.so -y -v error \
    -f lavfi -i "testsrc2=size=320x240:rate=30:duration=2" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=2" \
    -c:v libopenh264 -b:v 800k -pix_fmt yuv420p \
    -c:a aac -shortest files/imports/smoke-sample.mp4
fi
echo "SMOKE_ENCODER=$SMOKE_ENC"
if ! run_bundled libffmpeg.so -y -v error \
  -i files/imports/smoke-sample.mp4 \
  -vf "scale=320:240,crop=320:240,format=yuv420p,fps=30" \
  -c:v "$SMOKE_ENC" -b:v 800k -pix_fmt yuv420p \
  -c:a aac -movflags +faststart \
  files/exports/smoke-export.mp4 \
  || ! has_video files/exports/smoke-export.mp4; then
  if [[ "$SMOKE_ENC" == "libopenh264" ]]; then
    echo "FAIL: filtered export failed/no-video with libopenh264" >&2; exit 1
  fi
  echo "SMOKE_ENCODER_FALLBACK export h264_mediacodec failed/no-video, retrying libopenh264" >&2
  SMOKE_ENC=libopenh264
  run_bundled libffmpeg.so -y -v error \
    -i files/imports/smoke-sample.mp4 \
    -vf "scale=320:240,crop=320:240,format=yuv420p,fps=30" \
    -c:v libopenh264 -b:v 800k -pix_fmt yuv420p \
    -c:a aac -movflags +faststart \
    files/exports/smoke-export.mp4
  echo "SMOKE_ENCODER=$SMOKE_ENC"
fi
adb shell run-as "$PKG" ls -la files/imports files/exports

echo "== bundled ffprobe verifies the export"
run_bundled libffprobe.so -v error -show_format -show_streams \
  -of json files/exports/smoke-export.mp4 | tee /tmp/tc-probe.json
echo "PROBE_CODEC_LINES:"
grep -E 'codec_name|codec_type|codec_tag_string|width|height' \
  /tmp/tc-probe.json || echo "PROBE_NO_CODEC_LINES"
grep -q '"codec_name": "h264"' /tmp/tc-probe.json
grep -q '"codec_name": "aac"' /tmp/tc-probe.json

echo "== K2 drawtext burn-in with bundled OFL font (Latin + Gurmukhi)"
# The font pack ships as Flutter assets; extract the Gurmukhi font
# from the APK on the host and push it where run-as can read it.
FONT_TMP="$(mktemp -d)"
unzip -o -q "$APK" 'assets/flutter_assets/assets/fonts/*' -d "$FONT_TMP"
ls -la "$FONT_TMP/assets/flutter_assets/assets/fonts/"
for f in NotoSans-Regular.ttf NotoSans-Bold.ttf \
         NotoSansGurmukhi-Regular.ttf NotoSansGurmukhi-Bold.ttf \
         NotoSansDevanagari-Regular.ttf BebasNeue-Regular.ttf; do
  test -s "$FONT_TMP/assets/flutter_assets/assets/fonts/$f" || {
    echo "FAIL: bundled font $f missing from APK" >&2; exit 1; }
done
adb push "$FONT_TMP/assets/flutter_assets/assets/fonts/NotoSansGurmukhi-Bold.ttf" \
  /data/local/tmp/tongcut-gurmukhi.ttf >/dev/null
adb shell chmod 644 /data/local/tmp/tongcut-gurmukhi.ttf
run_bundled libffmpeg.so -y -v error \
  -f lavfi -i "color=c=black:s=640x360:r=30:d=1" \
  -vf "drawtext=fontfile=/data/local/tmp/tongcut-gurmukhi.ttf:text='TongCut ਟੌਂਗਕੱਟ':expansion=none:fontsize=64:fontcolor=white:x=(w-text_w)/2:y=(h-text_h)/2" \
  -frames:v 1 files/exports/drawtext-frame.png
# Non-blank proof: the burned-in frame PNG must be far larger than
# a pure-black frame PNG (text edges do not compress away). No
# signalstats/metadata filter: metadata depends on libavformat,
# which breaks the macOS shared-library link (circular dep).
run_bundled libffmpeg.so -y -v error \
  -f lavfi -i "color=c=black:s=640x360:r=30:d=1" \
  -frames:v 1 files/exports/blank-frame.png
adb shell run-as "$PKG" ls -la files/exports/ | tee /tmp/tc-exports.log
TEXT_SIZE="$(grep 'drawtext-frame.png' /tmp/tc-exports.log | awk '{print $5}')"
BLANK_SIZE="$(grep 'blank-frame.png' /tmp/tc-exports.log | awk '{print $5}')"
echo "drawtext frame PNG=$TEXT_SIZE bytes, blank=$BLANK_SIZE bytes"
awk -v t="$TEXT_SIZE" -v b="$BLANK_SIZE" 'BEGIN { exit !(t > b * 3) }' || {
  echo "FAIL: drawtext frame looks blank ($TEXT_SIZE vs $BLANK_SIZE)" >&2; exit 1; }

echo "== K2 subtitles burn-in (libass shaping, fontsdir= bundled font)"
# drawtext renders codepoints via freetype only; libass+harfbuzz is
# the shaped path for Gurmukhi captions, so prove that too.
# Gurmukhi-only text: libass here has NO fontconfig, so there is
# no fallback chain -- mixed Latin+Gurmukhi under FontName=Noto
# Sans Gurmukhi fails fontselect for Latin glyphs (exact verbose
# evidence 2027-01-01) and renders blank. Mixed-script caption
# fallback is a recorded limitation (docs/E2E_PROOF.md), not
# something this smoke may silently claim.
printf '1\n00:00:00,000 --> 00:00:02,000\n\340\250\237\340\251\214\340\250\202\340\250\227\340\250\225\340\251\261\340\250\237\n' \
  > "$FONT_TMP/smoke.srt"
adb push "$FONT_TMP/smoke.srt" /data/local/tmp/tongcut-smoke.srt >/dev/null
adb shell chmod 644 /data/local/tmp/tongcut-smoke.srt
# Product shape: whole font pack installed with original file
# names into one fontsdir (libass has no fontconfig on Android).
adb shell mkdir -p /data/local/tmp/tongcut-fonts
for f in NotoSans-Regular.ttf NotoSans-Bold.ttf \
         NotoSansGurmukhi-Regular.ttf NotoSansGurmukhi-Bold.ttf \
         NotoSansDevanagari-Regular.ttf BebasNeue-Regular.ttf; do
  adb push "$FONT_TMP/assets/flutter_assets/assets/fonts/$f" \
    "/data/local/tmp/tongcut-fonts/$f" >/dev/null
done
adb shell chmod 644 /data/local/tmp/tongcut-fonts/*
adb shell ls -la /data/local/tmp/tongcut-fonts
# Frame at t=0.5s (subtitle active), verbose so libass font
# messages land in the log/annotation if the frame is blank.
run_bundled libffmpeg.so -y -v verbose \
  -f lavfi -i "color=c=black:s=640x360:r=30:d=2" \
  -vf "subtitles=filename=/data/local/tmp/tongcut-smoke.srt:fontsdir=/data/local/tmp/tongcut-fonts:force_style='FontName=Noto Sans Gurmukhi,FontSize=48,PrimaryColour=&HFFFFFF&',trim=start_frame=15" \
  -frames:v 1 files/exports/subtitles-frame.png 2>&1 \
  | grep -v 'configuration:' | tee /tmp/tc-sub.log
echo "SUB_LOG:"
grep -iE 'libass|fontselect|subtitle|glyph' /tmp/tc-sub.log | grep -viE 'configuration:' | head -20 \
  || echo "SUB_LOG_NONE"
adb shell run-as "$PKG" ls -la files/exports/ | tee /tmp/tc-exports-sub.log
SUB_SIZE="$(grep 'subtitles-frame.png' /tmp/tc-exports-sub.log | awk '{print $5}')"
echo "subtitles frame PNG=$SUB_SIZE bytes, blank=$BLANK_SIZE bytes"
# Exact unmasked evidence: rendered 3,717 vs blank 1,501 bytes
# at FontSize=28 (2.48x) -- real glyphs, short word. >2x at
# FontSize=48 is the non-blank gate, not an arbitrary 3x.
awk -v t="$SUB_SIZE" -v b="$BLANK_SIZE" 'BEGIN { exit !(t > b * 2) }' || {
  echo "FAIL: subtitles frame looks blank ($SUB_SIZE vs $BLANK_SIZE)" >&2; exit 1; }

echo "== K2 MP3 + software encoder trial encodes"
run_bundled libffmpeg.so -y -v error \
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=1" \
  -c:a libmp3lame -b:a 128k files/exports/smoke.mp3
run_bundled libffprobe.so -v error -show_streams -of csv \
  files/exports/smoke.mp3 | tee /tmp/tc-mp3-probe.log
grep -q "mp3" /tmp/tc-mp3-probe.log
for enc in libopenh264 libkvazaar libvpx-vp9 libsvtav1; do
  case "$enc" in
    libvpx-vp9) out=files/exports/smoke-$enc.webm ;;
    *)          out=files/exports/smoke-$enc.mp4 ;;
  esac
  echo "-- trial encode $enc -> $out"
  run_bundled libffmpeg.so -y -v error \
    -f lavfi -i "testsrc2=size=160x120:rate=15:duration=1" \
    -c:v "$enc" -b:v 200k -pix_fmt yuv420p "$out"
  run_bundled libffprobe.so -v error -show_streams -of csv "$out" \
    | tee "/tmp/tc-probe-$enc.log"
  grep -q "video" "/tmp/tc-probe-$enc.log"
done

echo "OK emulator smoke passed (emulator only, not a real device)"
