#!/usr/bin/env bash
# macOS LGPL-clean FFmpeg build (I3). Per-arch dylibs, VideoToolbox HW.
# Arch: TC_MACOS_ARCHS="arm64 x86_64" (default: host arch). Universal
# binary = build both, then lipo each dylib (CI packaging step).
# Min macOS 13.
# External deps (packaging slice, 2026-12-26) are built per arch
# from DEPS_PIN.txt by scripts/build-deps-macos.sh into
# $TC_DEPS_PREFIX/<arch>/ first -- the macOS counterpart of the
# Android K2 deps. When TC_DEPS_PREFIX is set, TC_DEPS defaults to
# the shipped set (ass = libass/freetype/fribidi/harfbuzz
# drawtext+subtitles, lame MP3, opus, openh264/kvazaar/vpx/svtav1
# software encoders, dav1d AV1 decode, webp, system zlib) on top of
# VideoToolbox hardware, matching the Linux default set. Without a
# deps prefix the build stays native + VideoToolbox only
# (ffmpeg-ci proof build) and says so; that reduced build must not
# be packaged as a release (docs/DESKTOP_FFMPEG.md).
# NOT RUN on Linux prep host; CI macos runner is the proof.
set -euo pipefail
source "$(dirname "$0")/common.sh"
export TC_EXPECT_CONFIG="CONFIG_H264_VIDEOTOOLBOX_ENCODER CONFIG_HEVC_VIDEOTOOLBOX_ENCODER"
tc_parse_args "$@"
if [[ -z "${TC_DEPS+x}" && -n "${TC_DEPS_PREFIX:-}" ]]; then
  TC_DEPS="ass lame opus openh264 kvazaar vpx svtav1 dav1d webp zlib"
fi
: "${TC_DEPS:=}"
if [[ -n "$TC_DEPS" && "$TC_DEPS" != "zlib" && -z "${TC_DEPS_PREFIX:-}" ]]; then
  tc_die "TC_DEPS='$TC_DEPS' needs TC_DEPS_PREFIX (run scripts/build-deps-macos.sh first)"
fi
echo "macOS FFmpeg deps: '${TC_DEPS:-none (native + VideoToolbox only)}'"
ARCHS="${TC_MACOS_ARCHS:-$(uname -m)}"
MIN="${TC_MACOS_MIN:-13.0}"
for arch in $ARCHS; do
  saved_prefix="${TC_PREFIX:-}"; saved_build="${TC_BUILD_DIR:-}"
  saved_deps_prefix="${TC_DEPS_PREFIX:-}"
  TC_PREFIX="${TC_PREFIX:-$TC_REPO_ROOT/third_party/prefix/macos}/$arch"
  TC_BUILD_DIR="${TC_BUILD_DIR:-$TC_REPO_ROOT/third_party/build/macos}/$arch"
  extra_cflags="-mmacosx-version-min=$MIN"
  extra_ldflags="-mmacosx-version-min=$MIN"
  if [[ -n "$saved_deps_prefix" ]]; then
    TC_DEPS_PREFIX="$saved_deps_prefix/$arch"
    if [[ "${TC_DRY_RUN:-0}" != "1" && ! -d "$TC_DEPS_PREFIX/lib/pkgconfig" ]]; then
      tc_die "deps prefix $TC_DEPS_PREFIX missing -- run scripts/build-deps-macos.sh $arch first"
    fi
    # pkg-config covers most deps; lame has no .pc file, so the
    # prefix include/lib paths go on the configure line too
    # (mirrors build-android.sh). Absolute dep install names are
    # rewritten to @rpath by stage-desktop.sh.
    extra_cflags="$extra_cflags -I$TC_DEPS_PREFIX/include"
    extra_ldflags="$extra_ldflags -L$TC_DEPS_PREFIX/lib"
  fi
  tc_configure_and_build "macos-$arch" \
    --target-os=darwin --arch="$arch" --enable-cross-compile \
    --cc="xcrun -sdk macosx clang -arch $arch" \
    --extra-cflags="$extra_cflags" \
    --extra-ldflags="$extra_ldflags" \
    --install-name-dir=@rpath \
    --enable-videotoolbox --enable-audiotoolbox \
    --enable-encoder=h264_videotoolbox,hevc_videotoolbox \
    --enable-hwaccel=h264_videotoolbox,hevc_videotoolbox,vp9_videotoolbox,av1_videotoolbox
  TC_PREFIX="$saved_prefix"; TC_BUILD_DIR="$saved_build"
  TC_DEPS_PREFIX="$saved_deps_prefix"
done
