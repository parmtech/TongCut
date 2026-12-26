#!/usr/bin/env bash
# Stage CI-built iOS LGPL FFmpeg prefixes into frameworks +
# XCFrameworks for the Flutter app (K1). Staged files are build
# artefacts: git-ignored, never committed, rebuilt from the pinned
# LGPL source in CI (docs/IOS_FFMPEG.md).
#
# Usage:
#   stage-ios.sh [slice ...]     (default: device-arm64 sim-arm64)
# Slices must already be built with programs, e.g.:
#   TC_IOS_SLICES="device-arm64 sim-arm64" \
#     native/ffmpeg/scripts/build-ios.sh --with-programs
# Prefix/build dirs follow build-ios.sh defaults
# (third_party/prefix/ios/<slice>, third_party/build/ios/<slice>);
# override with TC_PREFIX_BASE / TC_BUILD_BASE / TC_SRC.
# Output: apps/tongcut/ios/Frameworks/<name>.xcframework
# (override TC_IOS_FRAMEWORKS_DIR).
#
# What it does, and why:
#   * Each LGPL shared library becomes a dynamic framework
#     (libavcodec.framework, ...) with install name
#     @rpath/libavcodec.framework/libavcodec; inter-library
#     references are rewritten to match. Dynamic frameworks keep
#     the LGPL relink/replace obligation honourable on iOS.
#   * iOS cannot spawn a bundled executable, so the FFmpeg/ffprobe
#     command-line front-ends (fftools objects from the
#     --with-programs build) are linked into
#     TongCutFFmpeg.framework with main renamed to
#     tongcut_ffmpeg_main / tongcut_ffprobe_main. The app dlopens
#     it and runs encodes in-process (TongCutFFmpegRunner.swift).
#     Two source-level adjustments are applied to the recompiled
#     front-end files only (upstream sources are not modified):
#       - ffmpeg.c: reset per-run globals at the start of each
#         run (signal state, nb_input/output_files/filtergraphs/
#         decoders counts whose arrays ffmpeg_cleanup frees but
#         does not recount, stdin/stats flags), so a second
#         in-process run cannot crash on stale counts or be
#         poisoned by a cancelled export.
#       - ffprobe.c: rename program_name/program_birth_year/
#         show_help_default so both
#         front-ends can live in one framework.
#   * Per-slice frameworks are assembled into XCFrameworks with
#     xcodebuild -create-xcframework. The Xcode "Embed Bundled
#     FFmpeg (K1)" script phase copies the matching slice into the
#     app bundle (embed-ios-frameworks.sh).
#   * Licence notices, per-slice build info and checksums are
#     staged alongside (ffmpeg-licence/) and embedded in the app.
#   * Fails closed: missing prefix/executables/objects, wrong
#     architecture, GPL library references, missing exported
#     symbols, or a slice that xcodebuild refuses all abort.
#
# Requires: Xcode command-line tools (clang, install_name_tool,
# otool, lipo, xcodebuild). macOS only.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
# shellcheck disable=SC1091
source "$REPO_ROOT/native/ffmpeg/VERSION_PIN.txt"

SLICES=("$@")
[[ ${#SLICES[@]} -gt 0 ]] || SLICES=(device-arm64 sim-arm64)
PREFIX_BASE="${TC_PREFIX_BASE:-$REPO_ROOT/third_party/prefix/ios}"
BUILD_BASE="${TC_BUILD_BASE:-$REPO_ROOT/third_party/build/ios}"
SRC="${TC_SRC:-$REPO_ROOT/third_party/ffmpeg-$FFMPEG_VERSION}"
OUT="${TC_IOS_FRAMEWORKS_DIR:-$REPO_ROOT/apps/tongcut/ios/Frameworks}"
MIN="${TC_IOS_MIN:-16.0}"
LIBS=(libavcodec libavformat libavfilter libavdevice libavutil
      libswscale libswresample)
FRAMEWORKS=("${LIBS[@]}" TongCutFFmpeg)

command -v xcodebuild >/dev/null || {
  echo "ERROR: xcodebuild not found (macOS + Xcode required)" >&2; exit 1; }
[[ -d "$SRC/fftools" ]] || {
  echo "ERROR: FFmpeg source not found at $SRC -- run fetch-verify.sh" >&2
  exit 1; }

WORK="$(mktemp -d /tmp/tongcut-ios-stage.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT/ffmpeg-licence"

framework_plist() { # <path> <name> <platform>
  cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>$2</string>
	<key>CFBundleIdentifier</key>
	<string>au.parmtech.tongcut.ffmpeg.$2</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$2</string>
	<key>CFBundlePackageType</key>
	<string>FMWK</string>
	<key>CFBundleShortVersionString</key>
	<string>$FFMPEG_VERSION</string>
	<key>CFBundleVersion</key>
	<string>$FFMPEG_VERSION</string>
	<key>CFBundleSupportedPlatforms</key>
	<array>
		<string>$3</string>
	</array>
	<key>MinimumOSVersion</key>
	<string>$MIN</string>
</dict>
</plist>
PLIST
}

privacy_manifest() { # <path>
  cat > "$1" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>NSPrivacyTracking</key>
	<false/>
	<key>NSPrivacyTrackingDomains</key>
	<array/>
	<key>NSPrivacyCollectedDataTypes</key>
	<array/>
	<key>NSPrivacyAccessedAPITypes</key>
	<array>
		<dict>
			<key>NSPrivacyAccessedAPIType</key>
			<string>NSPrivacyAccessedAPICategoryFileTimestamp</string>
			<key>NSPrivacyAccessedAPITypeReasons</key>
			<array>
				<string>C617.1</string>
			</array>
		</dict>
	</array>
</dict>
</plist>
PLIST
}

# Rewrite every reference to a bundled library in $1 to its
# framework install name.
rewrite_deps() {
  local binary="$1" dep lib
  while read -r dep; do
    for lib in "${LIBS[@]}"; do
      case "$dep" in
        *"$lib"*.dylib|*"$lib".framework/*)
          if [[ "$dep" != "@rpath/$lib.framework/$lib" ]]; then
            install_name_tool -change "$dep" \
              "@rpath/$lib.framework/$lib" "$binary"
          fi
          ;;
      esac
    done
  done < <(otool -L "$binary" | tail -n +2 | awk '{print $1}')
  # Sibling frameworks live next to this one in the app bundle.
  install_name_tool -add_rpath "@loader_path/.." "$binary" 2>/dev/null || true
}

for slice in "${SLICES[@]}"; do
  case "$slice" in
    device-arm64) sdk=iphoneos;        arch=arm64;  platform=iPhoneOS
                  minflag="-miphoneos-version-min=$MIN" ;;
    sim-arm64)    sdk=iphonesimulator; arch=arm64;  platform=iPhoneSimulator
                  minflag="-mios-simulator-version-min=$MIN" ;;
    sim-x86_64)   sdk=iphonesimulator; arch=x86_64; platform=iPhoneSimulator
                  minflag="-mios-simulator-version-min=$MIN" ;;
    *) echo "ERROR: unsupported slice: $slice" >&2; exit 1 ;;
  esac
  prefix="$PREFIX_BASE/$slice"
  build="$BUILD_BASE/$slice"
  [[ -x "$prefix/bin/ffmpeg" && -x "$prefix/bin/ffprobe" ]] || {
    echo "ERROR: $prefix/bin/ffmpeg|ffprobe missing -- build with" \
         "build-ios.sh --with-programs first" >&2; exit 1; }
  [[ -f "$build/config.h" && -d "$build/fftools" ]] || {
    echo "ERROR: $build missing config.h/fftools objects" >&2; exit 1; }
  sysroot="$(xcrun -sdk "$sdk" --show-sdk-path)"
  slice_out="$WORK/$slice"
  mkdir -p "$slice_out"
  echo "== staging iOS slice $slice (sdk=$sdk arch=$arch) =="

  for lib in "${LIBS[@]}"; do
    src=""
    for candidate in "$prefix/lib/$lib".*.dylib "$prefix/lib/$lib.dylib"; do
      if [[ -f "$candidate" && ! -L "$candidate" ]]; then
        src="$candidate"; break
      fi
    done
    [[ -n "$src" ]] || {
      echo "ERROR: $lib dylib not found under $prefix/lib" >&2; exit 1; }
    fw="$slice_out/$lib.framework"
    mkdir -p "$fw/Headers"
    cp "$src" "$fw/$lib"
    chmod 755 "$fw/$lib"
    if [[ -d "$prefix/include/$lib" ]]; then
      cp "$prefix/include/$lib"/*.h "$fw/Headers/" 2>/dev/null || true
    fi
    framework_plist "$fw/Info.plist" "$lib" "$platform"
    privacy_manifest "$fw/PrivacyInfo.xcprivacy"
    install_name_tool -id "@rpath/$lib.framework/$lib" "$fw/$lib"
    rewrite_deps "$fw/$lib"
  done

  # --- TongCutFFmpeg.framework: fftools front-ends, in-process ---
  patched="$WORK/patched-$slice"
  mkdir -p "$patched"
  # ffmpeg.c: rename main + reset per-run signal state (see header).
  sed -e 's/^int main(int argc, char \*\*argv)/int tongcut_ffmpeg_main(int argc, char **argv)/' \
      -e 's/init_dynload();/init_dynload(); received_nb_signals = 0; received_sigterm = 0; ffmpeg_exited = 0; transcode_init_done = 0; nb_input_files = 0; nb_output_files = 0; nb_filtergraphs = 0; nb_decoders = 0; nb_output_dumped = 0; copy_ts_first_pts = AV_NOPTS_VALUE; progress_avio = NULL; vstats_file = NULL; stdin_interaction = 1; print_stats = -1; do_benchmark = 0; do_benchmark_all = 0; copy_ts = 0; start_at_zero = 0; exit_on_error = 0; filter_complex_nbthreads = 0;/' \
      "$SRC/fftools/ffmpeg.c" > "$patched/ffmpeg.c"
  grep -q "tongcut_ffmpeg_main" "$patched/ffmpeg.c" || {
    echo "ERROR: ffmpeg.c main rename failed (upstream changed?)" >&2; exit 1; }
  grep -q "nb_input_files = 0" "$patched/ffmpeg.c" || {
    echo "ERROR: ffmpeg.c signal-reset patch failed" >&2; exit 1; }
  # ffprobe.c: rename main + its program_name/program_birth_year
  # definitions (uses keep referring to the shared externs).
  sed -e 's/^int main(int argc, char \*\*argv)/int tongcut_ffprobe_main(int argc, char **argv)/' \
      -e 's/^const char program_name\[\]/const char tongcut_ffprobe_program_name[]/' \
      -e 's/^const int program_birth_year/const int tongcut_ffprobe_program_birth_year/' \
      -e 's/show_help_default/tongcut_ffprobe_show_help_default/g' \
      "$SRC/fftools/ffprobe.c" > "$patched/ffprobe.c"
  grep -q "tongcut_ffprobe_main" "$patched/ffprobe.c" || {
    echo "ERROR: ffprobe.c main rename failed (upstream changed?)" >&2; exit 1; }

  cc=(xcrun -sdk "$sdk" clang -arch "$arch" -isysroot "$sysroot"
      "$minflag" -O2 -fPIC -std=c17
      -I"$build" -I"$SRC" -I"$SRC/fftools" -I"$prefix/include")
  "${cc[@]}" -c "$patched/ffmpeg.c" -o "$patched/ffmpeg.o"
  "${cc[@]}" -c "$patched/ffprobe.c" -o "$patched/ffprobe.o"

  # fftools objects from the --with-programs build, minus the two
  # front-end mains recompiled above and ffplay (not built).
  objects=("$patched/ffmpeg.o" "$patched/ffprobe.o")
  while IFS= read -r object; do
    case "$(basename "$object")" in
      ffmpeg.o|ffprobe.o|ffplay*.o) continue ;;
    esac
    objects+=("$object")
  done < <(find "$build/fftools" -name '*.o' | sort)
  [[ ${#objects[@]} -gt 10 ]] || {
    echo "ERROR: too few fftools objects under $build/fftools" >&2; exit 1; }
  echo "fftools objects: ${#objects[@]}"

  fw="$slice_out/TongCutFFmpeg.framework"
  mkdir -p "$fw/Headers"
  cat > "$fw/Headers/TongCutFFmpeg.h" <<'HEADER'
// TongCut in-process FFmpeg front-ends (K1). The app dlopens this
// framework and calls these renamed FFmpeg/ffprobe mains on a
// serial queue; see TongCutFFmpegRunner.swift. LGPL-2.1-or-later,
// same licence as the bundled FFmpeg libraries.
#ifndef TONGCUT_FFMPEG_H
#define TONGCUT_FFMPEG_H
int tongcut_ffmpeg_main(int argc, char **argv);
int tongcut_ffprobe_main(int argc, char **argv);
#endif
HEADER
  framework_plist "$fw/Info.plist" "TongCutFFmpeg" "$platform"
  privacy_manifest "$fw/PrivacyInfo.xcprivacy"
  link_frameworks=()
  for lib in "${LIBS[@]}"; do link_frameworks+=(-framework "$lib"); done
  xcrun -sdk "$sdk" clang -arch "$arch" -isysroot "$sysroot" "$minflag" \
    -dynamiclib -Wl,-headerpad_max_install_names \
    -install_name "@rpath/TongCutFFmpeg.framework/TongCutFFmpeg" \
    -Wl,-rpath,@loader_path/.. \
    -o "$fw/TongCutFFmpeg" \
    "${objects[@]}" \
    -F"$slice_out" "${link_frameworks[@]}" \
    -framework VideoToolbox -framework AudioToolbox \
    -framework CoreMedia -framework CoreVideo \
    -framework CoreFoundation -framework CoreGraphics \
    -framework Security -liconv -lz -lbz2 -lm
  rewrite_deps "$fw/TongCutFFmpeg"

  # --- fail-closed verification for this slice -------------------
  for name in "${FRAMEWORKS[@]}"; do
    binary="$slice_out/$name.framework/$name"
    [[ -s "$binary" ]] || {
      echo "FAIL: $binary missing/empty" >&2; exit 1; }
    archs="$(lipo -info "$binary")"
    case "$archs" in
      *"$arch"*) ;;
      *) echo "FAIL: $binary archs '$archs' do not include $arch" >&2; exit 1 ;;
    esac
    if otool -L "$binary" | grep -qiE 'x264|x265|xvid|fdk-aac|vidstab|rubberband'; then
      echo "FAIL: $binary references a GPL/nonfree library" >&2
      otool -L "$binary" >&2
      exit 1
    fi
    echo "$slice $name: $(otool -L "$binary" | head -2 | tail -1 | awk '{print $1}')"
  done
  symbols="$(nm -gU "$slice_out/TongCutFFmpeg.framework/TongCutFFmpeg")"
  for symbol in tongcut_ffmpeg_main tongcut_ffprobe_main; do
    grep -q "_$symbol" <<<"$symbols" || {
      echo "FAIL: TongCutFFmpeg.framework does not export $symbol" >&2
      exit 1; }
  done
  # VideoToolbox encoders must be compiled into the staged build.
  grep -qs "^CONFIG_H264_VIDEOTOOLBOX_ENCODER=yes" \
    "$build/ffbuild/config.mak" || {
    echo "FAIL: h264_videotoolbox not enabled in $slice build" >&2; exit 1; }
  grep -qs "^CONFIG_HEVC_VIDEOTOOLBOX_ENCODER=yes" \
    "$build/ffbuild/config.mak" || {
    echo "FAIL: hevc_videotoolbox not enabled in $slice build" >&2; exit 1; }
  "$SCRIPT_DIR/check-no-gpl.sh" "$build"

  if [[ -f "$prefix/tongcut-ffmpeg-build-info.txt" ]]; then
    cp "$prefix/tongcut-ffmpeg-build-info.txt" \
       "$OUT/ffmpeg-licence/BUILD_INFO-$slice.txt"
  fi
done

# --- XCFrameworks -------------------------------------------------
for name in "${FRAMEWORKS[@]}"; do
  args=()
  for slice in "${SLICES[@]}"; do
    args+=(-framework "$WORK/$slice/$name.framework")
  done
  rm -rf "$OUT/$name.xcframework"
  xcodebuild -create-xcframework "${args[@]}" \
    -output "$OUT/$name.xcframework"
  echo "OK $OUT/$name.xcframework"
  find "$OUT/$name.xcframework" -maxdepth 2 -name '*.framework' | sort
done

cp "$REPO_ROOT/native/ffmpeg/LICENCE_NOTICES.md" \
   "$OUT/ffmpeg-licence/LICENCE_NOTICES.md"
{
  echo "slices=${SLICES[*]}"
  echo "ffmpeg_version=$FFMPEG_VERSION"
  (cd "$OUT" && find . -name '*.xcframework' -maxdepth 1 | sort)
} > "$OUT/ffmpeg-licence/STAGING_INFO.txt"
# Marker: a staged tree must embed completely or fail the build
# (embed-ios-frameworks.sh). Deleting Frameworks/ removes the
# marker and returns to an honest UI-only build.
touch "$OUT/.tongcut-require-bundled"

echo "OK staged iOS FFmpeg (${SLICES[*]}) -> $OUT"
ls -la "$OUT"
