#!/usr/bin/env bash
# Stage a CI-built Android FFmpeg prefix into the Flutter app's
# jniLibs (J2). The staged files are build artefacts: git-ignored,
# never committed, rebuilt from the pinned LGPL source in CI.
#
# Usage:
#   stage-android.sh <abi> [prefix-dir] [jniLibs-dir]
# Defaults:
#   prefix-dir  third_party/prefix/android/<abi>
#   jniLibs-dir apps/tongcut/android/app/src/main/jniLibs
#
# What it does, and why:
#   * FFmpeg installs versioned shared libraries
#     (libavcodec.so.62.3.100, SONAME libavcodec.so.62). Android only
#     extracts/packages plain `lib*.so` files from jniLibs, so each
#     library is copied unversioned (libavcodec.so) and its SONAME +
#     every DT_NEEDED reference to a bundled library is rewritten to
#     the unversioned name with patchelf. The libraries stay shared
#     and replaceable (LGPL relink obligation), just renamed.
#   * The ffmpeg/ffprobe executables are staged as libffmpeg.so /
#     libffprobe.so: Android forbids executing code from app data
#     directories, but files extracted to the native library
#     directory may be executed. This is the standard way to ship a
#     native executable inside an APK/AAB.
#   * Licence notices + build info are copied into Android assets
#     (assets/ffmpeg/) so they ship inside the app.
#   * Fails closed: missing executables/libraries, versioned
#     DT_NEEDED leftovers, GPL library references, or a non-ELF
#     artefact all abort staging.
#
# Requires: patchelf, readelf (binutils). Optional: TC_STRIP
# (path to llvm-strip) to strip staged files.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"

ABI="${1:-}"
[[ -n "$ABI" ]] || { echo "usage: stage-android.sh <abi> [prefix] [jniLibs]" >&2; exit 1; }
case "$ABI" in
  arm64-v8a|armeabi-v7a|x86_64|x86) ;;
  *) echo "ERROR: unsupported ABI: $ABI" >&2; exit 1 ;;
esac
PREFIX="${2:-$REPO_ROOT/third_party/prefix/android/$ABI}"
JNILIBS="${3:-$REPO_ROOT/apps/tongcut/android/app/src/main/jniLibs}"
DEST="$JNILIBS/$ABI"
ASSETS="$REPO_ROOT/apps/tongcut/android/app/src/main/assets/ffmpeg"

command -v patchelf >/dev/null || {
  echo "ERROR: patchelf not found (apt-get install patchelf)" >&2; exit 1; }
command -v readelf >/dev/null || {
  echo "ERROR: readelf not found (apt-get install binutils)" >&2; exit 1; }
[[ -x "$PREFIX/bin/ffmpeg" && -x "$PREFIX/bin/ffprobe" ]] || {
  echo "ERROR: $PREFIX/bin/ffmpeg|ffprobe missing -- build with" \
       "build-android.sh --with-programs first" >&2; exit 1; }

# Bundled library set (LGPL FFmpeg core). libavdevice is included
# because --with-programs enables it for the lavfi indev (sample
# clip / synthetic sources).
LIBS=(libavcodec libavformat libavfilter libavdevice libavutil libswscale libswresample)
# External deps (K2): when TC_DEPS_PREFIX points at the per-ABI deps
# prefix built by build-deps-android.sh, its shared libraries are
# staged the same way (unversioned name, rewritten SONAME/DT_NEEDED)
# so drawtext/subtitles (libass/freetype/fribidi/harfbuzz), MP3
# (libmp3lame), Opus and the software encoders (openh264/kvazaar/
# vpx/SvtAv1) load on device. A dep library missing from the prefix
# fails staging closed; without TC_DEPS_PREFIX nothing extra is
# staged and the DT_NEEDED check below still fails closed if the
# FFmpeg build was linked against unstaged deps.
DEP_LIBS=()
if [[ -n "${TC_DEPS_PREFIX:-}" ]]; then
  DEP_LIBS=(libass libfreetype libfribidi libharfbuzz libmp3lame
            libopus libopenh264 libkvazaar libvpx libSvtAv1Enc)
  [[ -d "$TC_DEPS_PREFIX/lib" ]] || {
    echo "ERROR: TC_DEPS_PREFIX=$TC_DEPS_PREFIX has no lib/ -- run build-deps-android.sh first" >&2
    exit 1; }
fi
ALL_LIBS=("${LIBS[@]}" ${DEP_LIBS[@]+"${DEP_LIBS[@]}"})

mkdir -p "$DEST" "$ASSETS"
# Start clean so a stale library from an older build can never ship.
rm -f "$DEST"/*.so

for lib in "${ALL_LIBS[@]}"; do
  # Real file behind the symlink chain, e.g. libavcodec.so.62.3.100.
  # FFmpeg libs live in $PREFIX, external deps in $TC_DEPS_PREFIX.
  src=""
  for candidate in "$PREFIX/lib/$lib.so".*.* "$PREFIX/lib/$lib.so" \
      ${TC_DEPS_PREFIX:+"$TC_DEPS_PREFIX/lib/$lib.so".*.*} \
      ${TC_DEPS_PREFIX:+"$TC_DEPS_PREFIX/lib/$lib.so"} \
      ${TC_DEPS_PREFIX:+"$TC_DEPS_PREFIX/lib64/$lib.so".*.*} \
      ${TC_DEPS_PREFIX:+"$TC_DEPS_PREFIX/lib64/$lib.so"}; do
    if [[ -f "$candidate" && ! -L "$candidate" ]]; then
      src="$candidate"; break
    fi
  done
  [[ -n "$src" ]] || {
    echo "ERROR: $lib not found under $PREFIX/lib${TC_DEPS_PREFIX:+ or $TC_DEPS_PREFIX/lib}" >&2; exit 1; }
  cp "$src" "$DEST/$lib.so"
  chmod 755 "$DEST/$lib.so"
  patchelf --set-soname "$lib.so" "$DEST/$lib.so"
done

cp "$PREFIX/bin/ffmpeg"  "$DEST/libffmpeg.so"
cp "$PREFIX/bin/ffprobe" "$DEST/libffprobe.so"
chmod 755 "$DEST/libffmpeg.so" "$DEST/libffprobe.so"

# libc++_shared.so is the NDK C++ runtime, NOT an Android system
# library: C++ deps (libvpx, libSvtAv1Enc) DT_NEEDED it, and
# without it staged the bundled ffmpeg cannot even link on
# device/emulator ("CANNOT LINK EXECUTABLE ... library
# libc++_shared.so not found", exact failure the unmasked
# emulator CI exposed 2027-01-01; the verification allowlist
# below wrongly treated it as a system library). Stage it from
# the pinned NDK whenever external deps are staged, fail closed.
if [[ ${#DEP_LIBS[@]} -gt 0 ]]; then
  case "$ABI" in
    arm64-v8a)   triple=aarch64-linux-android ;;
    armeabi-v7a) triple=arm-linux-androideabi ;;
    x86_64)      triple=x86_64-linux-android ;;
    x86)         triple=i686-linux-android ;;
  esac
  libcxx=""
  for candidate in \
    "${ANDROID_NDK_HOME:-}/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib/$triple/libc++_shared.so" \
    "${ANDROID_NDK_HOME:-}/toolchains/llvm/prebuilt/darwin-x86_64/sysroot/usr/lib/$triple/libc++_shared.so" \
    "${ANDROID_NDK_HOME:-}/sources/cxx-stl/llvm-libc++/libs/$ABI/libc++_shared.so"; do
    if [[ -f "$candidate" ]]; then libcxx="$candidate"; break; fi
  done
  [[ -n "$libcxx" ]] || {
    echo "ERROR: libc++_shared.so not found under ANDROID_NDK_HOME=${ANDROID_NDK_HOME:-<unset>} for $ABI/$triple" >&2
    exit 1; }
  cp "$libcxx" "$DEST/libc++_shared.so"
  chmod 755 "$DEST/libc++_shared.so"
  echo "staged libc++_shared.so from $libcxx"
fi

# Rewrite every DT_NEEDED that points at a bundled library from its
# versioned SONAME (libavcodec.so.62) to the staged name
# (libavcodec.so), in libraries and executables alike.
for f in "$DEST"/*.so; do
  for lib in "${ALL_LIBS[@]}"; do
    while read -r needed; do
      case "$needed" in
        "$lib.so".*)
          patchelf --replace-needed "$needed" "$lib.so" "$f" ;;
      esac
    done < <(readelf -d "$f" 2>/dev/null \
      | sed -n 's/.*Shared library: \[\(.*\)\].*/\1/p')
  done
  # No RUNPATH into the CI build tree may survive into the APK.
  patchelf --remove-rpath "$f" 2>/dev/null || true
  if [[ -n "${TC_STRIP:-}" ]]; then
    "$TC_STRIP" --strip-unneeded "$f"
  fi
done

# --- fail-closed verification -------------------------------------
fail=0
for f in "$DEST"/*.so; do
  if ! readelf -h "$f" >/dev/null 2>&1; then
    echo "FAIL: $f is not an ELF file" >&2; fail=1; continue
  fi
  # Architecture must match the ABI directory it is staged into.
  machine="$(readelf -h "$f" | sed -n 's/.*Machine:[[:space:]]*//p')"
  case "$ABI:$machine" in
    arm64-v8a:*AArch64*|x86_64:*X86-64*|armeabi-v7a:*ARM*|x86:*80386*) ;;
    *) echo "FAIL: $f machine '$machine' does not match ABI $ABI" >&2
       fail=1 ;;
  esac
  needed="$(readelf -d "$f" | sed -n 's/.*Shared library: \[\(.*\)\].*/\1/p')"
  while read -r n; do
    [[ -z "$n" ]] && continue
    case "$n" in
      libavcodec.so|libavformat.so|libavfilter.so|libavdevice.so|\
      libavutil.so|libswscale.so|libswresample.so|\
      libass.so|libfreetype.so|libfribidi.so|libharfbuzz.so|\
      libmp3lame.so|libopus.so|libopenh264.so|libkvazaar.so|\
      libvpx.so|libSvtAv1Enc.so|libc++_shared.so)
        ;; # bundled, staged above (FFmpeg core + K2 deps + NDK libc++)
      libc.so|libm.so|libdl.so|liblog.so|libandroid.so|\
      libmediandk.so|libz.so|libstdc++.so|\
      libOpenSLES.so|libEGL.so|libGLESv2.so|libjnigraphics.so|\
      libnativewindow.so|libcamera2ndk.so|libvulkan.so)
        ;; # Android system libraries, present on device/emulator
      libx264*|libx265*|libxvid*|libfdk-aac*|libvidstab*|librubberband*)
        echo "FAIL: $f needs GPL/nonfree $n" >&2; fail=1 ;;
      *)
        # A dependency that is neither staged nor an Android system
        # library would fail to load on device. Fail here instead:
        # stage the dep (and record its licence) or drop it.
        echo "FAIL: $f needs unstaged library $n" >&2; fail=1 ;;
    esac
  done <<< "$needed"
  soname="$(readelf -d "$f" | sed -n 's/.*Library soname: \[\(.*\)\].*/\1/p')"
  case "$soname" in
    *.so.*) echo "FAIL: $f has versioned SONAME $soname" >&2; fail=1 ;;
  esac
done
for lib in "${ALL_LIBS[@]}" libffmpeg libffprobe \
  ${DEP_LIBS[@]:+libc++_shared}; do
  [[ -s "$DEST/$lib.so" ]] || {
    echo "FAIL: staged $lib.so missing/empty" >&2; fail=1; }
done
[[ $fail -eq 0 ]] || { echo "ERROR: staging verification failed" >&2; exit 1; }

# Licence notices + exact build record ship inside the app.
cp "$REPO_ROOT/native/ffmpeg/LICENCE_NOTICES.md" "$ASSETS/LICENCE_NOTICES.md"
if [[ -f "$PREFIX/tongcut-ffmpeg-build-info.txt" ]]; then
  cp "$PREFIX/tongcut-ffmpeg-build-info.txt" "$ASSETS/BUILD_INFO.txt"
fi
{
  echo "abi=$ABI"
  echo "staged_from=$PREFIX"
  (cd "$DEST" && sha256sum ./*.so)
} > "$ASSETS/SHA256SUMS-$ABI.txt"

echo "OK staged Android FFmpeg ($ABI) -> $DEST"
ls -la "$DEST"
