#!/usr/bin/env bash
# macOS LGPL-clean FFmpeg build (I3). Per-arch dylibs, VideoToolbox HW.
# Arch: TC_MACOS_ARCHS="arm64 x86_64" (default: host arch). Universal
# binary = build both, then lipo each dylib (CI packaging step).
# Min macOS 13. Deps cross-built per arch into $TC_DEPS_PREFIX/<arch>;
# default TC_DEPS empty (native + VideoToolbox) until deps land.
# NOT RUN on Linux prep host; CI macos runner is the proof.
set -euo pipefail
source "$(dirname "$0")/common.sh"
export TC_EXPECT_CONFIG="CONFIG_H264_VIDEOTOOLBOX_ENCODER CONFIG_HEVC_VIDEOTOOLBOX_ENCODER"
tc_parse_args "$@"
: "${TC_DEPS:=}"
ARCHS="${TC_MACOS_ARCHS:-$(uname -m)}"
MIN="${TC_MACOS_MIN:-13.0}"
for arch in $ARCHS; do
  saved_prefix="${TC_PREFIX:-}"; saved_build="${TC_BUILD_DIR:-}"
  saved_deps_prefix="${TC_DEPS_PREFIX:-}"
  TC_PREFIX="${TC_PREFIX:-$TC_REPO_ROOT/third_party/prefix/macos}/$arch"
  TC_BUILD_DIR="${TC_BUILD_DIR:-$TC_REPO_ROOT/third_party/build/macos}/$arch"
  [[ -n "$saved_deps_prefix" ]] && TC_DEPS_PREFIX="$saved_deps_prefix/$arch"
  tc_configure_and_build "macos-$arch" \
    --target-os=darwin --arch="$arch" --enable-cross-compile \
    --cc="xcrun -sdk macosx clang -arch $arch" \
    --extra-cflags="-mmacosx-version-min=$MIN" \
    --extra-ldflags="-mmacosx-version-min=$MIN" \
    --install-name-dir=@rpath \
    --enable-videotoolbox --enable-audiotoolbox \
    --enable-encoder=h264_videotoolbox,hevc_videotoolbox \
    --enable-hwaccel=h264_videotoolbox,hevc_videotoolbox,vp9_videotoolbox,av1_videotoolbox
  TC_PREFIX="$saved_prefix"; TC_BUILD_DIR="$saved_build"
  TC_DEPS_PREFIX="$saved_deps_prefix"
done
