#!/usr/bin/env bash
# Stage a CI-built pinned LGPL FFmpeg prefix into the desktop app
# bundle layout (N2). The staged files are build artefacts:
# git-ignored, never committed, rebuilt from the pinned LGPL source
# in CI (same pattern as stage-android.sh / stage-ios.sh).
#
# Usage:
#   stage-desktop.sh <linux|windows|macos> [prefix-dir] [dest-dir]
# Defaults:
#   prefix  linux:   third_party/prefix/linux
#           windows: third_party/prefix/windows-x64
#           macos:   third_party/prefix/macos/<host-arch>
#                    (universal: pass third_party/prefix/macos/universal
#                    + TC_DEPS_PREFIX=third_party/deps/macos/universal,
#                    from scripts/make-universal-macos.sh, slice 15)
#   dest    apps/tongcut/<platform>/ffmpeg-bundle
#
# Bundle layout (what the app resolver in media_gateway.dart and
# the platform build files expect):
#   ffmpeg-bundle/ffmpeg[.exe]        ffprobe[.exe]
#   ffmpeg-bundle/lib/*.so.*          (Linux, rpath $ORIGIN)
#   ffmpeg-bundle/lib/*.dylib         (macOS, @rpath + @loader_path)
#   ffmpeg-bundle/*.dll               (Windows, beside the .exe)
#   ffmpeg-bundle/LICENCE_NOTICES.md  tongcut-ffmpeg-build-info.txt
#   ffmpeg-bundle/BUNDLED_FFMPEG.txt  (manifest + SHA-256 per file)
# The platform build then copies ffmpeg-bundle/ into the app as
# ffmpeg/ (Linux bundle dir / Windows install dir /
# Contents/Resources/ffmpeg on macOS).
#
# External dependency libraries are bundled too (transitive closure
# of DT_NEEDED / DLL imports / otool -L), except OS/driver libraries
# that must come from the host (libc/libstdc++/libva/libdrm/GL on
# Linux, System32 DLLs on Windows, /usr/lib + /System on macOS).
# A clean machine therefore needs no system FFmpeg and none of the
# codec libraries installed. (Linux libva/libdrm are bundled too:
# FFmpeg links them for VAAPI, so without them the binary would not
# even start on a machine with no VAAPI stack; the VAAPI driver
# itself still comes from the host at encode time.) Fails closed:
# missing binaries, an
# unresolved non-system library, a GPL buildconf, or a staged
# binary that does not run with a clean environment all abort.
#
# Windows: run under MSYS2 UCRT64 (same shell as build-windows.sh).
# TC_DEPS_PREFIX may point at the pinned-deps prefix
# (third_party/deps/windows) whose DLLs are bundled as well.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
# shellcheck disable=SC1091
source "$REPO_ROOT/native/ffmpeg/VERSION_PIN.txt"

PLATFORM="${1:-}"
case "$PLATFORM" in
  linux)   DEFAULT_PREFIX="$REPO_ROOT/third_party/prefix/linux" ;;
  windows) DEFAULT_PREFIX="$REPO_ROOT/third_party/prefix/windows-x64" ;;
  macos)   DEFAULT_PREFIX="$REPO_ROOT/third_party/prefix/macos/$(uname -m)" ;;
  *) echo "usage: stage-desktop.sh <linux|windows|macos> [prefix] [dest]" >&2; exit 1 ;;
esac
PREFIX="${2:-$DEFAULT_PREFIX}"
DEST="${3:-$REPO_ROOT/apps/tongcut/$PLATFORM/ffmpeg-bundle}"
# Absolute paths: rpath/DLL checks and clean-env runs must not
# depend on the caller's cwd.
mkdir -p "$DEST"
DEST="$(cd "$DEST" && pwd)"
[[ -d "$PREFIX" ]] || { echo "ERROR: prefix $PREFIX missing -- build FFmpeg first" >&2; exit 1; }
PREFIX="$(cd "$PREFIX" && pwd)"

EXE_SUFFIX=""
[[ "$PLATFORM" == "windows" ]] && EXE_SUFFIX=".exe"
for bin in ffmpeg ffprobe; do
  [[ -f "$PREFIX/bin/$bin$EXE_SUFFIX" ]] || {
    echo "ERROR: $PREFIX/bin/$bin$EXE_SUFFIX missing -- build with --with-programs first" >&2
    exit 1; }
done

# Start clean so a stale library from an older build never ships.
rm -rf "$DEST/lib" "$DEST"/*.dll "$DEST"/ffmpeg "$DEST"/ffprobe \
       "$DEST"/ffmpeg.exe "$DEST"/ffprobe.exe \
       "$DEST"/LICENCE_NOTICES.md "$DEST"/tongcut-ffmpeg-build-info.txt \
       "$DEST"/BUNDLED_FFMPEG.txt
mkdir -p "$DEST/lib"
cp "$PREFIX/bin/ffmpeg$EXE_SUFFIX" "$DEST/ffmpeg$EXE_SUFFIX"
cp "$PREFIX/bin/ffprobe$EXE_SUFFIX" "$DEST/ffprobe$EXE_SUFFIX"
chmod 755 "$DEST/ffmpeg$EXE_SUFFIX" "$DEST/ffprobe$EXE_SUFFIX"

is_system_linux_lib() {
  case "$1" in
    libc.so.*|libm.so.*|libdl.so.*|libpthread.so.*|librt.so.*|\
    libresolv.so.*|libstdc++.so.*|libgcc_s.so.*|ld-linux*.so.*|\
    libGL.so.*|libEGL.so.*|libvulkan.so.*|libX11.so.*|libxcb.so.*|\
    libXext.so.*|libXfixes.so.*|libXrender.so.*|libxkbcommon.so.*)
      return 0 ;;
    *) return 1 ;;
  esac
}

stage_linux() {
  command -v patchelf >/dev/null || { echo "ERROR: patchelf not found" >&2; exit 1; }
  command -v readelf >/dev/null || { echo "ERROR: readelf not found" >&2; exit 1; }
  # Transitive DT_NEEDED closure. Resolution order for a needed
  # soname: FFmpeg prefix, pinned-deps prefix, then wherever ldd
  # resolves it on this build machine (distro -dev packages; exact
  # versions are recorded in the CI artifact, see DEPS_PIN.txt).
  local queue=("$DEST/ffmpeg" "$DEST/ffprobe")
  local seen=" " qi=0
  local file needed src resolved
  while [[ $qi -lt ${#queue[@]} ]]; do
    file="${queue[$qi]}"; qi=$((qi + 1))
    while read -r needed; do
      [[ -n "$needed" ]] || continue
      is_system_linux_lib "$needed" && continue
      case "$seen" in *" $needed "*) continue ;; esac
      seen="$seen$needed "
      src=""
      for candidate in "$PREFIX/lib/$needed" \
          ${TC_DEPS_PREFIX:+"$TC_DEPS_PREFIX/lib/$needed"} \
          ${TC_DEPS_PREFIX:+"$TC_DEPS_PREFIX/lib64/$needed"}; do
        [[ -e "$candidate" ]] && { src="$candidate"; break; }
      done
      if [[ -z "$src" ]]; then
        resolved="$(LD_LIBRARY_PATH="$PREFIX/lib${TC_DEPS_PREFIX:+:$TC_DEPS_PREFIX/lib}" \
          ldd "$file" 2>/dev/null | awk -v n="$needed" '$1==n {print $3}')"
        [[ -n "$resolved" && -e "$resolved" ]] && src="$resolved"
      fi
      [[ -n "$src" ]] || {
        echo "ERROR: cannot resolve bundled library $needed (needed by $file)" >&2
        exit 1; }
      cp -L "$src" "$DEST/lib/$needed"
      chmod 755 "$DEST/lib/$needed"
      patchelf --set-rpath '$ORIGIN' "$DEST/lib/$needed"
      queue+=("$DEST/lib/$needed")
    done < <(readelf -d "$file" 2>/dev/null \
             | sed -n 's/.*Shared library: \[\(.*\)\].*/\1/p')
  done
  patchelf --set-rpath '$ORIGIN/lib' "$DEST/ffmpeg" "$DEST/ffprobe"
  # No unresolved non-system library may remain.
  local notfound
  notfound="$(env -i PATH=/usr/bin:/bin ldd "$DEST/ffmpeg" "$DEST/ffprobe" 2>/dev/null \
              | grep 'not found' || true)"
  [[ -z "$notfound" ]] || { echo "ERROR: unresolved libraries: $notfound" >&2; exit 1; }
}

stage_windows() {
  # FFmpeg + pinned-deps DLLs first, then the transitive closure of
  # MSYS2 UCRT64 DLLs (opus/lame/vpx/openh264/...). System32 DLLs
  # are the host's and are never copied.
  local dll
  for dll in "$PREFIX"/bin/*.dll \
             "$REPO_ROOT"/third_party/deps/windows/bin/*.dll; do
    [[ -e "$dll" ]] || continue
    cp "$dll" "$DEST/$(basename "$dll")"
  done
  if [[ -n "${TC_DEPS_PREFIX:-}" ]]; then
    for dll in "$TC_DEPS_PREFIX"/bin/*.dll; do
      [[ -e "$dll" ]] || continue
      cp "$dll" "$DEST/$(basename "$dll")"
    done
  fi
  local queue=("$DEST/ffmpeg.exe" "$DEST/ffprobe.exe")
  local seen=" " qi=0
  local file dep_path dep_name
  while [[ $qi -lt ${#queue[@]} ]]; do
    file="${queue[$qi]}"; qi=$((qi + 1))
    while read -r dep_path; do
      [[ -n "$dep_path" ]] || continue
      dep_name="$(basename "$dep_path")"
      case "$dep_path" in
        /c/Windows/*|/C/Windows/*) continue ;;
      esac
      case "$seen" in *" $dep_name "*) continue ;; esac
      seen="$seen$dep_name "
      if [[ ! -e "$DEST/$dep_name" ]]; then
        [[ -e "$dep_path" ]] || {
          echo "ERROR: cannot resolve bundled DLL $dep_name (needed by $file)" >&2
          exit 1; }
        cp "$dep_path" "$DEST/$dep_name"
      fi
      queue+=("$DEST/$dep_name")
    done < <(PATH="$DEST:$PREFIX/bin${TC_DEPS_PREFIX:+:$TC_DEPS_PREFIX/bin}:/ucrt64/bin:$PATH" \
             ldd "$file" 2>/dev/null | awk '{print $3}' | grep -E '\.dll$' || true)
  done
  rmdir "$DEST/lib" 2>/dev/null || true
}

stage_macos() {
  command -v otool >/dev/null || { echo "ERROR: otool not found" >&2; exit 1; }
  command -v install_name_tool >/dev/null || {
    echo "ERROR: install_name_tool not found" >&2; exit 1; }
  # Transitive otool -L closure for non-system dylibs. FFmpeg is
  # built with --install-name-dir=@rpath (build-macos.sh); any
  # other absolute dep (future Homebrew/pinned deps) is rewritten
  # to @rpath/<basename> and copied into lib/.
  local queue=("$DEST/ffmpeg" "$DEST/ffprobe")
  local seen=" " qi=0
  local file dep dep_name src
  while [[ $qi -lt ${#queue[@]} ]]; do
    file="${queue[$qi]}"; qi=$((qi + 1))
    while read -r dep; do
      [[ -n "$dep" ]] || continue
      case "$dep" in
        /usr/lib/*|/System/*) continue ;;
      esac
      dep_name="$(basename "$dep")"
      # The file's own install name shows up in otool -L for libs.
      [[ "$dep_name" == "$(basename "$file")" ]] && continue
      if [[ "$dep" != "@rpath/$dep_name" ]]; then
        install_name_tool -change "$dep" "@rpath/$dep_name" "$file"
      fi
      case "$seen" in *" $dep_name "*) continue ;; esac
      seen="$seen$dep_name "
      src=""
      for candidate in "$PREFIX/lib/$dep_name" \
          ${TC_DEPS_PREFIX:+"$TC_DEPS_PREFIX/lib/$dep_name"} "$dep"; do
        [[ -e "$candidate" ]] && { src="$candidate"; break; }
      done
      [[ -n "$src" ]] || {
        echo "ERROR: cannot resolve bundled dylib $dep (needed by $file)" >&2
        exit 1; }
      cp -L "$src" "$DEST/lib/$dep_name"
      chmod 755 "$DEST/lib/$dep_name"
      install_name_tool -id "@rpath/$dep_name" "$DEST/lib/$dep_name"
      queue+=("$DEST/lib/$dep_name")
    # Dep lines start with a tab. For a universal (fat) binary
    # otool -L prints one section per arch with unindented
    # "<file> (architecture <arch>):" headers -- the tab filter
    # keeps those headers out of the dep list (slice 15).
    done < <(otool -L "$file" | awk '/^\t/ {print $1}' | sort -u)
  done
  local f
  for f in "$DEST/ffmpeg" "$DEST/ffprobe"; do
    install_name_tool -add_rpath "@loader_path/lib" "$f" 2>/dev/null || true
  done
  for f in "$DEST"/lib/*.dylib; do
    [[ -e "$f" ]] || continue
    install_name_tool -add_rpath "@loader_path" "$f" 2>/dev/null || true
  done
  # install_name_tool invalidates signatures; arm64 refuses to run
  # unsigned/modified binaries, so ad-hoc sign the staged set. A
  # release build must re-sign with Developer ID + notarize (N5);
  # ad-hoc here is only so the bundled binaries execute.
  for f in "$DEST/ffmpeg" "$DEST/ffprobe" "$DEST"/lib/*.dylib; do
    [[ -e "$f" ]] || continue
    codesign --force --sign - "$f" >/dev/null 2>&1 || {
      echo "ERROR: ad-hoc codesign failed for $f" >&2; exit 1; }
  done
}

case "$PLATFORM" in
  linux) stage_linux ;;
  windows) stage_windows ;;
  macos) stage_macos ;;
esac

# Licence notices + build provenance ship beside the binaries.
cp "$REPO_ROOT/native/ffmpeg/LICENCE_NOTICES.md" "$DEST/LICENCE_NOTICES.md"
if [[ -f "$PREFIX/tongcut-ffmpeg-build-info.txt" ]]; then
  cp "$PREFIX/tongcut-ffmpeg-build-info.txt" "$DEST/tongcut-ffmpeg-build-info.txt"
else
  echo "ERROR: $PREFIX/tongcut-ffmpeg-build-info.txt missing (provenance)" >&2
  exit 1
fi

# The staged binary must run with a clean environment (no
# LD_LIBRARY_PATH / PATH help, no system FFmpeg) and be LGPL-clean.
echo "== staged $PLATFORM FFmpeg: clean-env version + licence gate =="
env -i PATH=/usr/bin:/bin HOME="${TMPDIR:-/tmp}" \
  "$DEST/ffmpeg$EXE_SUFFIX" -hide_banner -version | head -2
env -i PATH=/usr/bin:/bin HOME="${TMPDIR:-/tmp}" \
  "$DEST/ffprobe$EXE_SUFFIX" -hide_banner -version | head -1
env -i PATH=/usr/bin:/bin HOME="${TMPDIR:-/tmp}" \
  "$DEST/ffmpeg$EXE_SUFFIX" -hide_banner -buildconf > "$DEST/.buildconf.txt"
"$SCRIPT_DIR/check-no-gpl.sh" --buildconf "$DEST/.buildconf.txt"
rm -f "$DEST/.buildconf.txt"

# Manifest with per-file SHA-256 (provenance for the exact bundle).
{
  echo "platform=$PLATFORM"
  echo "ffmpeg_version=$FFMPEG_VERSION"
  echo "ffmpeg_tarball_sha256=$FFMPEG_SHA256"
  echo "licence=LGPL-2.1-or-later (--disable-gpl --disable-nonfree --disable-version3)"
  (cd "$DEST" && find . -type f ! -name BUNDLED_FFMPEG.txt | sort | while read -r f; do
     if command -v sha256sum >/dev/null; then sha256sum "$f";
     else shasum -a 256 "$f"; fi
   done)
} > "$DEST/BUNDLED_FFMPEG.txt"

echo "OK staged $PLATFORM bundled FFmpeg -> $DEST"
find "$DEST" -type f | sort | sed "s|$DEST/|  |"
