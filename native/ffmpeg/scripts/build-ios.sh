#!/usr/bin/env bash
# iOS LGPL-clean FFmpeg build (I3). Dynamic frameworks -> XCFramework.
# Slices: TC_IOS_SLICES="device-arm64 sim-arm64 sim-x86_64"
# (default device-arm64). Min iOS 16. VideoToolbox HW encode.
# Dynamic (not static .a) so LGPL relink/replace is possible; embed
# licence notices + privacy manifest in the app. Deps per slice into
# $TC_DEPS_PREFIX/<slice>; default TC_DEPS empty (native+VT) for now.
# NOT RUN on Linux prep host; CI macos runner / owner's Mac is proof.
set -euo pipefail
source "$(dirname "$0")/common.sh"
export TC_EXPECT_CONFIG="CONFIG_H264_VIDEOTOOLBOX_ENCODER CONFIG_HEVC_VIDEOTOOLBOX_ENCODER"
tc_parse_args "$@"
: "${TC_DEPS:=}"
SLICES="${TC_IOS_SLICES:-device-arm64}"
MIN="${TC_IOS_MIN:-16.0}"
for slice in $SLICES; do
  case "$slice" in
    device-arm64) sdk=iphoneos;        arch=arm64;  minflag="-miphoneos-version-min=$MIN" ;;
    sim-arm64)    sdk=iphonesimulator; arch=arm64;  minflag="-mios-simulator-version-min=$MIN" ;;
    sim-x86_64)   sdk=iphonesimulator; arch=x86_64; minflag="-mios-simulator-version-min=$MIN" ;;
    *) tc_die "unsupported slice: $slice" ;;
  esac
  saved_prefix="${TC_PREFIX:-}"; saved_build="${TC_BUILD_DIR:-}"
  saved_deps_prefix="${TC_DEPS_PREFIX:-}"
  TC_PREFIX="${TC_PREFIX:-$TC_REPO_ROOT/third_party/prefix/ios}/$slice"
  TC_BUILD_DIR="${TC_BUILD_DIR:-$TC_REPO_ROOT/third_party/build/ios}/$slice"
  [[ -n "$saved_deps_prefix" ]] && TC_DEPS_PREFIX="$saved_deps_prefix/$slice"
  tc_configure_and_build "ios-$slice" \
    --target-os=darwin --arch="$arch" --enable-cross-compile \
    --cc="xcrun -sdk $sdk clang -arch $arch" \
    --extra-cflags="$minflag -fPIC" \
    --extra-ldflags="$minflag" \
    --install-name-dir=@rpath \
    --enable-videotoolbox --enable-audiotoolbox \
    --enable-encoder=h264_videotoolbox,hevc_videotoolbox \
    --enable-hwaccel=h264_videotoolbox,hevc_videotoolbox,vp9_videotoolbox,av1_videotoolbox
  TC_PREFIX="$saved_prefix"; TC_BUILD_DIR="$saved_build"
  TC_DEPS_PREFIX="$saved_deps_prefix"
done
echo "note: assemble XCFramework from per-slice dylibs with xcodebuild -create-xcframework (packaging step, CI)"
