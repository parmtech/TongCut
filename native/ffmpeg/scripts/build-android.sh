#!/usr/bin/env bash
set -euo pipefail
# Android: NDK clang, per-ABI shared .so (arm64-v8a primary, armeabi-v7a, x86_64 emu).
# NOT RUN in prep (no NDK here). CI: ubuntu + pinned NDK r27+ (record exact), API 26+ (MediaCodec surface).
# HW: --enable-mediacodec --enable-decoder=h264_mediacodec,hevc_mediacodec
#     --enable-encoder=h264_mediacodec,hevc_mediacodec --enable-jni
# Toolchain: $NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android26-clang
# Flags: --target-os=android --arch=aarch64 --enable-cross-compile --cross-prefix=... 
#        --sysroot=$NDK/.../sysroot --extra-cflags="-fPIC" ; 16KB page-size alignment:
#        -Wl,-z,max-page-size=16384 (Play requirement, verify in CI)
# Deps cross-built first into $PREFIX per ABI (opus/lame/vpx/openh264/ass/...).
# Ship .so in APK/AAB (shared = LGPL relinkable); strip, keep symbols for crash reports.
echo "TODO CI: implement per BUILD_PLAN.md §Android"; exit 2
