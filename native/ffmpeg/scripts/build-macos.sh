#!/usr/bin/env bash
set -euo pipefail
# macOS: arm64 + x86_64 universal dylibs, VideoToolbox HW, min macOS 13.
# NOT RUN in prep. CI: macos runner, pinned Xcode; codesign + notarize app bundle.
# Flags: --target-os=darwin --enable-videotoolbox
#        --enable-encoder=h264_videotoolbox,hevc_videotoolbox
#        per-arch build then lipo -create; install_name @rpath; hardened runtime.
echo "TODO CI: implement per BUILD_PLAN.md §macOS"; exit 2
