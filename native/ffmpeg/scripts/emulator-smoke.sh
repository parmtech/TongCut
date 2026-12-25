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
set -euo pipefail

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
           libswresample.so; do
  grep -q "$lib" /tmp/tc-libs.log || {
    echo "FAIL: $lib not extracted to $LIB_DIR" >&2; exit 1; }
done

run_bundled() {
  # run-as: execute as the app user, exactly like the Dart gateway.
  adb shell run-as "$PKG" env "LD_LIBRARY_PATH=$LIB_DIR" \
    "$LIB_DIR/$1" "${@:2}"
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

echo "== synthetic clip + filtered export (bundled ffmpeg only)"
adb shell run-as "$PKG" mkdir -p files/imports files/exports
run_bundled libffmpeg.so -y -v error \
  -f lavfi -i "testsrc2=size=320x240:rate=30:duration=2" \
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=2" \
  -c:v h264_mediacodec -b:v 800k -pix_fmt yuv420p \
  -c:a aac -shortest files/imports/smoke-sample.mp4
run_bundled libffmpeg.so -y -v error \
  -i files/imports/smoke-sample.mp4 \
  -vf "scale=320:240,crop=320:240,format=yuv420p,fps=30" \
  -c:v h264_mediacodec -b:v 800k -pix_fmt yuv420p \
  -c:a aac -movflags +faststart \
  files/exports/smoke-export.mp4
adb shell run-as "$PKG" ls -la files/imports files/exports

echo "== bundled ffprobe verifies the export"
run_bundled libffprobe.so -v error -show_format -show_streams \
  -of json files/exports/smoke-export.mp4 | tee /tmp/tc-probe.json
grep -q '"codec_name": "h264"' /tmp/tc-probe.json
grep -q '"codec_name": "aac"' /tmp/tc-probe.json

echo "OK emulator smoke passed (emulator only, not a real device)"
