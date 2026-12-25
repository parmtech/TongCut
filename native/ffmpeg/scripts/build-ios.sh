#!/usr/bin/env bash
set -euo pipefail
# iOS: Xcode clang, arm64 device + arm64/x86_64 simulator -> dynamic XCFramework.
# NOT RUN in prep (no Xcode/macOS here). CI: macos runner, pinned Xcode.
# HW: --enable-videotoolbox --enable-encoder=h264_videotoolbox,hevc_videotoolbox
#     --enable-decoder=h264,hevc (VT via hwaccel) ; frameworks: VideoToolbox,
#     CoreMedia, CoreVideo, AudioToolbox, AVFoundation.
# Flags: --target-os=darwin --arch=arm64 --enable-cross-compile
#        --cc="xcrun -sdk iphoneos clang -arch arm64" --extra-cflags="-miphoneos-version-min=16.0"
# LGPL: dynamic framework (not static .a) so user can relink/replace; embed notices.
# Bitcode off; privacy manifest + required-reason APIs audit for App Store.
echo "TODO CI: implement per BUILD_PLAN.md §iOS"; exit 2
