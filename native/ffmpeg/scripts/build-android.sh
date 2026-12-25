#!/usr/bin/env bash
# Android LGPL-clean FFmpeg build (I3). Per-ABI shared .so for the AAB.
# HW encode: MediaCodec (h264/hevc/vp9/av1_mediacodec) + JNI.
# Requires: ANDROID_NDK_HOME (pinned NDK r27+ in CI), API 26+.
# ABIs: TC_ANDROID_ABIS="arm64-v8a armeabi-v7a x86_64" (default arm64-v8a).
# External deps must be cross-built per ABI into
#   $TC_DEPS_PREFIX/<abi>/  first; default TC_DEPS is empty (native +
#   MediaCodec only) until the deps cross-build lands -- VP9/AV1 then
#   rely on MediaCodec hardware, H.264/H.265 likewise. That is honest
#   matrix state, not a silent gap: see ENCODER_MATRIX.md.
set -euo pipefail
source "$(dirname "$0")/common.sh"
export TC_EXPECT_CONFIG="CONFIG_H264_MEDIACODEC_ENCODER CONFIG_HEVC_MEDIACODEC_ENCODER"
tc_parse_args "$@"
: "${TC_DEPS:=}"
API="${TC_ANDROID_API:-26}"
ABIS="${TC_ANDROID_ABIS:-arm64-v8a}"

if [[ "${TC_DRY_RUN:-0}" != "1" ]]; then
  [[ -n "${ANDROID_NDK_HOME:-}" ]] || tc_die \
    "ANDROID_NDK_HOME not set (pinned NDK r27+ required)"
fi
NDK="${ANDROID_NDK_HOME:-/opt/android-ndk}"
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
# macOS build hosts use darwin-x86_64 prebuilt dir.
[[ -d "$TOOLCHAIN" ]] || TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/darwin-x86_64"

for abi in $ABIS; do
  case "$abi" in
    arm64-v8a)   triple=aarch64-linux-android;  arch=aarch64 ;;
    armeabi-v7a) triple=armv7a-linux-androideabi; arch=arm ;;
    x86_64)      triple=x86_64-linux-android;   arch=x86_64 ;;
    *) tc_die "unsupported ABI: $abi" ;;
  esac
  cc="$TOOLCHAIN/bin/${triple}${API}-clang"
  # Per-ABI prefix/build/deps so ABIs never overwrite each other.
  TC_PREFIX_ABI="${TC_PREFIX:-$TC_REPO_ROOT/third_party/prefix/android}/$abi"
  TC_BUILD_ABI="${TC_BUILD_DIR:-$TC_REPO_ROOT/third_party/build/android}/$abi"
  saved_prefix="${TC_PREFIX:-}"; saved_build="${TC_BUILD_DIR:-}"
  saved_deps_prefix="${TC_DEPS_PREFIX:-}"
  TC_PREFIX="$TC_PREFIX_ABI"; TC_BUILD_DIR="$TC_BUILD_ABI"
  [[ -n "$saved_deps_prefix" ]] && TC_DEPS_PREFIX="$saved_deps_prefix/$abi"
  tc_configure_and_build "android-$abi" \
    --target-os=android --arch="$arch" --enable-cross-compile \
    --cc="$cc" --cxx="${cc}++" \
    --ar="$TOOLCHAIN/bin/llvm-ar" --ranlib="$TOOLCHAIN/bin/llvm-ranlib" \
    --strip="$TOOLCHAIN/bin/llvm-strip" \
    --sysroot="$TOOLCHAIN/sysroot" \
    --extra-cflags="-fPIC" \
    --extra-ldflags="-Wl,-z,max-page-size=16384" \
    --enable-jni --enable-mediacodec \
    --enable-encoder=h264_mediacodec,hevc_mediacodec,vp9_mediacodec,av1_mediacodec \
    --enable-decoder=h264_mediacodec,hevc_mediacodec
  TC_PREFIX="$saved_prefix"; TC_BUILD_DIR="$saved_build"
  TC_DEPS_PREFIX="$saved_deps_prefix"
done
