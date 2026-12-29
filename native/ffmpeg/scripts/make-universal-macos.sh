#!/usr/bin/env bash
# Lipo-merge the per-arch macOS FFmpeg prefixes into one universal
# (arm64+x86_64) prefix (slice 15, blueprint 9.5).
#
# Usage: make-universal-macos.sh [prefix-root]
#   prefix-root default: third_party/prefix/macos
#   reads  <root>/arm64/{bin,lib} and <root>/x86_64/{bin,lib}
#          (build-macos.sh with TC_MACOS_ARCHS="arm64 x86_64" and
#          per-arch pinned deps from build-deps-macos.sh)
#   writes <root>/universal/{bin,lib} + tongcut-ffmpeg-build-info.txt
#          (stage-desktop.sh macos <root>/universal then stages it;
#          TC_DEPS_PREFIX must point at a deps prefix whose dylibs
#          are ALSO universal -- see below)
#
# Dependency dylibs: the per-arch deps prefixes
# (third_party/deps/macos/{arm64,x86_64}) are merged the same way
# into third_party/deps/macos/universal when TC_MACOS_DEPS_ROOT is
# set or the default layout exists, so stage-desktop.sh's closure
# copies universal dylibs. A dylib present for one arch only is a
# hard failure (fail closed): a universal ffmpeg linking a
# single-arch libass would crash on the other arch, and shipping
# that silently is exactly what this script exists to prevent.
#
# Honest scope: this proves both slices exist and link (lipo
# -archs asserted per file). Only the host-arch slice executes in
# CI; the other slice's execution needs that hardware.
# NOTE: macOS /bin/bash is 3.2 -- no associative arrays.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
ROOT="${1:-$REPO_ROOT/third_party/prefix/macos}"
DEPS_ROOT="${TC_MACOS_DEPS_ROOT:-$REPO_ROOT/third_party/deps/macos}"

[[ "$(uname -s)" == "Darwin" ]] || {
  echo "ERROR: make-universal-macos.sh runs on macOS only (lipo)" >&2
  exit 1; }
command -v lipo >/dev/null || { echo "ERROR: lipo not found" >&2; exit 1; }

assert_archs() { # $1=file $2=expected-archs-substring-check
  local archs
  archs="$(lipo -archs "$1" 2>/dev/null || echo unknown)"
  case " $archs " in
    *" arm64 "*) ;;
    *) echo "FAIL: $1 archs '$archs' missing arm64" >&2; return 1 ;;
  esac
  case " $archs " in
    *" x86_64 "*) ;;
    *) echo "FAIL: $1 archs '$archs' missing x86_64" >&2; return 1 ;;
  esac
  echo "OK universal $1 ($archs)"
}

# merge_tree <arm64-dir> <x86_64-dir> <universal-dir> <subdir...>
# Every regular file under each subdir must exist in BOTH arch
# trees with the same relative path; Mach-O files are lipo-merged,
# anything else must be byte-identical or it fails closed.
merge_tree() {
  local arm="$1" x86="$2" out="$3"; shift 3
  local sub rel fail=0
  rm -rf "$out"
  mkdir -p "$out"
  for sub in "$@"; do
    [[ -d "$arm/$sub" ]] || {
      echo "FAIL: $arm/$sub missing -- build arm64 first" >&2; exit 1; }
    [[ -d "$x86/$sub" ]] || {
      echo "FAIL: $x86/$sub missing -- build x86_64 first" >&2; exit 1; }
    mkdir -p "$out/$sub"
    # Union of relative file paths (symlinks resolved: versioned
    # dylib symlinks become real universal files; stage-desktop
    # copies by soname and the bundle needs no symlink farm).
    (cd "$arm/$sub" && find . \( -type f -o -type l \) | sort) > /tmp/tc-uni-arm.txt
    (cd "$x86/$sub" && find . \( -type f -o -type l \) | sort) > /tmp/tc-uni-x86.txt
    if ! diff -u /tmp/tc-uni-arm.txt /tmp/tc-uni-x86.txt > /tmp/tc-uni-diff.txt; then
      echo "FAIL: $sub file sets differ between arm64 and x86_64:" >&2
      cat /tmp/tc-uni-diff.txt >&2
      exit 1
    fi
    while IFS= read -r rel; do
      rel="${rel#./}"
      # Build-system text (pkg-config/cmake/libtool files) embeds
      # the per-arch prefix path and is not shipped in the bundle;
      # it is copied separately for the deps prefix below.
      case "$rel" in
        pkgconfig/*|cmake/*|*.la) continue ;;
      esac
      mkdir -p "$out/$sub/$(dirname "$rel")"
      if lipo -archs "$arm/$sub/$rel" >/dev/null 2>&1; then
        lipo -create "$arm/$sub/$rel" "$x86/$sub/$rel" \
          -output "$out/$sub/$rel" || {
          echo "FAIL: lipo -create failed for $sub/$rel" >&2; fail=1; continue; }
        chmod 755 "$out/$sub/$rel"
        assert_archs "$out/$sub/$rel" || fail=1
      else
        cmp -s "$arm/$sub/$rel" "$x86/$sub/$rel" || {
          echo "FAIL: non-Mach-O $sub/$rel differs between archs" >&2
          fail=1; continue; }
        cp "$arm/$sub/$rel" "$out/$sub/$rel"
      fi
    done < /tmp/tc-uni-arm.txt
  done
  [[ $fail -eq 0 ]] || { echo "ERROR: universal merge failed" >&2; exit 1; }
}

echo "== universal FFmpeg prefix: $ROOT/universal =="
merge_tree "$ROOT/arm64" "$ROOT/x86_64" "$ROOT/universal" bin lib
for bin in ffmpeg ffprobe; do
  [[ -x "$ROOT/universal/bin/$bin" ]] || {
    echo "FAIL: universal bin/$bin missing" >&2; exit 1; }
done
# Provenance: both per-arch build-info files, labelled.
{
  echo "platform=macos-universal"
  echo "archs=arm64 x86_64"
  for arch in arm64 x86_64; do
    echo "--- $arch ---"
    cat "$ROOT/$arch/tongcut-ffmpeg-build-info.txt"
  done
} > "$ROOT/universal/tongcut-ffmpeg-build-info.txt"

if [[ -d "$DEPS_ROOT/arm64/lib" && -d "$DEPS_ROOT/x86_64/lib" ]]; then
  echo "== universal deps prefix: $DEPS_ROOT/universal =="
  merge_tree "$DEPS_ROOT/arm64" "$DEPS_ROOT/x86_64" \
    "$DEPS_ROOT/universal" lib
  # Headers/pkg-config are arch-independent text; copy from arm64
  # so the universal prefix is a complete deps prefix.
  for sub in include lib/pkgconfig; do
    if [[ -d "$DEPS_ROOT/arm64/$sub" ]]; then
      mkdir -p "$DEPS_ROOT/universal/$sub"
      cp -R "$DEPS_ROOT/arm64/$sub/." "$DEPS_ROOT/universal/$sub/"
    fi
  done
else
  echo "FAIL: deps prefixes $DEPS_ROOT/{arm64,x86_64}/lib missing;" >&2
  echo "a universal FFmpeg needs universal deps (build-deps-macos.sh" >&2
  echo "arm64 and x86_64 first)" >&2
  exit 1
fi

echo "OK universal macOS FFmpeg + deps (arm64+x86_64, lipo-asserted)"
echo "stage with: TC_DEPS_PREFIX=$DEPS_ROOT/universal \\"
echo "  native/ffmpeg/scripts/stage-desktop.sh macos $ROOT/universal"
