#!/bin/sh
# Embed staged iOS FFmpeg XCFramework slices into the app bundle
# (K1). Run by the Runner target's "Embed Bundled FFmpeg (K1)"
# script phase; also runnable manually with the Xcode build
# environment set (PROJECT_DIR, TARGET_BUILD_DIR,
# FRAMEWORKS_FOLDER_PATH, PLATFORM_NAME, ARCHS).
#
# Why a script phase instead of file references: the staged
# XCFrameworks are CI-built artefacts (git-ignored, never
# committed). Referencing them in project.pbxproj would break
# every UI-only build made without staging (mirrors the Android
# jniLibs rule). Behaviour:
#   * Frameworks/ staged (marker file present, or
#     TONGCUT_REQUIRE_BUNDLED_FFMPEG=1): embed the slice matching
#     PLATFORM_NAME/ARCHS and fail closed if any framework or the
#     matching slice is missing.
#   * Not staged: warn and succeed — the app builds UI-only and
#     media calls fail honestly at runtime
#     (TongCutFFmpegRunner.frameworkMissing).
set -eu

PROJECT_DIR="${PROJECT_DIR:-$(cd "$(dirname "$0")/../../../apps/tongcut/ios" && pwd)}"
FRAMEWORKS_SRC="$PROJECT_DIR/Frameworks"
DEST="${TARGET_BUILD_DIR:?TARGET_BUILD_DIR not set}/${FRAMEWORKS_FOLDER_PATH:-Frameworks}"
PLATFORM="${PLATFORM_NAME:-iphoneos}"
ARCHS="${ARCHS:-arm64}"

case "$PLATFORM:$ARCHS" in
  iphoneos:*arm64*)            SLICE_DIR="ios-arm64" ;;
  iphonesimulator:*arm64*)     SLICE_DIR="ios-arm64-simulator" ;;
  iphonesimulator:*x86_64*)    SLICE_DIR="ios-x86_64-simulator" ;;
  *)
    echo "error: unsupported iOS platform/archs: $PLATFORM / $ARCHS" >&2
    exit 1
    ;;
esac

REQUIRE=0
[ "${TONGCUT_REQUIRE_BUNDLED_FFMPEG:-}" = "1" ] && REQUIRE=1
[ -f "$FRAMEWORKS_SRC/.tongcut-require-bundled" ] && REQUIRE=1

if [ ! -d "$FRAMEWORKS_SRC/TongCutFFmpeg.xcframework" ]; then
  if [ "$REQUIRE" = "1" ]; then
    echo "error: bundled FFmpeg required but $FRAMEWORKS_SRC/TongCutFFmpeg.xcframework is missing -- run native/ffmpeg/scripts/stage-ios.sh" >&2
    exit 1
  fi
  echo "warning: bundled FFmpeg not staged (apps/tongcut/ios/Frameworks missing); building UI-only, media calls will fail honestly. See docs/IOS_FFMPEG.md"
  exit 0
fi

mkdir -p "$DEST"
for xcframework in "$FRAMEWORKS_SRC"/*.xcframework; do
  name="$(basename "$xcframework" .xcframework)"
  slice="$xcframework/$SLICE_DIR/$name.framework"
  if [ ! -d "$slice" ]; then
    echo "error: $name.xcframework has no $SLICE_DIR slice for $PLATFORM/$ARCHS -- restage with that slice (stage-ios.sh)" >&2
    exit 1
  fi
  rm -rf "$DEST/$name.framework"
  cp -R "$slice" "$DEST/$name.framework"
  # Drop headers/module artefacts Xcode would otherwise complain
  # about in an embedded framework; binaries + plists stay.
  rm -rf "$DEST/$name.framework/Headers" "$DEST/$name.framework/Modules"
  if [ "${CODE_SIGNING_ALLOWED:-YES}" = "YES" ]; then
    identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
    [ -n "$identity" ] || identity="-"
    codesign --force --sign "$identity" --timestamp=none \
      "$DEST/$name.framework"
  fi
  echo "embedded $name.framework ($SLICE_DIR)"
done

# Licence notices + build info ship inside the app bundle.
if [ -d "$FRAMEWORKS_SRC/ffmpeg-licence" ]; then
  APP_DIR="${TARGET_BUILD_DIR}/${FULL_PRODUCT_NAME:-Runner.app}"
  rm -rf "$APP_DIR/ffmpeg-licence"
  cp -R "$FRAMEWORKS_SRC/ffmpeg-licence" "$APP_DIR/ffmpeg-licence"
  echo "embedded ffmpeg-licence/"
fi

test -s "$DEST/TongCutFFmpeg.framework/TongCutFFmpeg" || {
  echo "error: TongCutFFmpeg.framework binary missing after embed" >&2
  exit 1
}
echo "OK embedded bundled FFmpeg ($SLICE_DIR) -> $DEST"
