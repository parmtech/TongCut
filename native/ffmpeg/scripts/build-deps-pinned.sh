#!/usr/bin/env bash
# Build the pinned-source deps TongCut needs that distro/MSYS2 repos do
# not reliably provide (J3): kvazaar (H.265 software encode, BSD-3),
# nv-codec-headers (NVENC, MIT, header-only), libvpl (QSV, MIT).
# Fetches each tarball from DEPS_PIN.txt, verifies SHA-256 fail-closed,
# builds shared libs into a deps prefix FFmpeg configure can consume
# via TC_DEPS_PREFIX (pkg-config). Works under MSYS2 UCRT64 (Windows
# CI) and Linux. Requires: curl, tar, cmake, ninja (or make), compiler.
# Usage: build-deps-pinned.sh <prefix> [kvazaar] [nv-codec-headers] [libvpl]
set -euo pipefail
PREFIX="${1:?usage: build-deps-pinned.sh <prefix> [deps...]}"; shift
DEPS="${*:-kvazaar nv-codec-headers libvpl}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PIN="$SCRIPT_DIR/../DEPS_PIN.txt"
WORK="${TC_DEPS_WORK:-$(dirname "$PREFIX")/deps-src}"
mkdir -p "$PREFIX" "$WORK"
# Absolute prefix: cmake/pkg-config files must not contain relative paths.
PREFIX="$(cd "$PREFIX" && pwd)"; WORK="$(cd "$WORK" && pwd)"
JOBS="${TC_JOBS:-$(nproc 2>/dev/null || echo 4)}"
GEN="Ninja"; command -v ninja >/dev/null || GEN="Unix Makefiles"

fetch() { # $1=name -> sets SRC dir, verifies hash
  local name="$1" row version url sha file
  row="$(grep -E "^${name}\|" "$PIN" | tr -d '\r')" || { echo "FAIL: $name not in DEPS_PIN" >&2; exit 1; }
  version="$(cut -d'|' -f2 <<<"$row")"; url="$(cut -d'|' -f4 <<<"$row")"
  sha="$(cut -d'|' -f5 <<<"$row")"; file="$WORK/$(basename "$url")"
  # A cached tarball may be truncated/corrupt (actions/cache,
  # interrupted download): verify first, and on mismatch delete
  # and re-download (up to 3 attempts total) before failing
  # closed. The pin itself never changes. Any previously
  # extracted tree from a bad tarball is discarded too.
  local attempt=0
  while ! { [[ -f "$file" ]] && echo "$sha  $file" | sha256sum -c - >/dev/null 2>&1; }; do
    attempt=$((attempt + 1))
    if [[ "$attempt" -gt 3 ]]; then
      echo "FAIL: SHA-256 mismatch for $name after $((attempt - 1)) download attempts" >&2
      rm -f "$file"; exit 1
    fi
    rm -f "$file"
    rm -rf "$WORK/${name}-${version}" "$WORK/${name}-${version}.tmp"
    echo "fetch $name attempt $attempt: $url"
    curl -fsSL --retry 3 --retry-delay 2 -o "$file.part" "$url" || {
      echo "FAIL: download failed for $name (attempt $attempt)" >&2
      rm -f "$file.part"; continue; }
    mv "$file.part" "$file"
  done
  echo "$sha  $file" | sha256sum -c -
  SRC="$WORK/${name}-${version}"
  if [[ ! -d "$SRC" ]]; then
    mkdir -p "$SRC.tmp"; tar -xf "$file" -C "$SRC.tmp" --strip-components=1
    mv "$SRC.tmp" "$SRC"
  fi
  echo "== $name $version (pin verified) -> $PREFIX"
}

for dep in $DEPS; do
  fetch "$dep"
  case "$dep" in
    kvazaar)
      cmake -S "$SRC" -B "$SRC/build" -G "$GEN" \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DBUILD_SHARED_LIBS=ON -DBUILD_TESTS=OFF
      cmake --build "$SRC/build" -j"$JOBS"
      cmake --install "$SRC/build"
      ;;
    nv-codec-headers)
      make -C "$SRC" install PREFIX="$PREFIX"
      ;;
    libvpl)
      # MinGW fix (J3): upstream guard `#if _MSC_VER < 1400` is true
      # when _MSC_VER is undefined, defining a wcscpy_s macro that
      # clashes with mingw stralign.h. Narrow it to real MSVC.
      if [[ "$(uname -s)" == MINGW* || "$(uname -s)" == MSYS* ]]; then
        sed -i 's/^#if _MSC_VER < 1400/#if defined(_MSC_VER) \&\& _MSC_VER < 1400/' \
          "$SRC/libvpl/src/windows/mfx_dispatcher_defs.h"
      fi
      cmake -S "$SRC" -B "$SRC/build" -G "$GEN" \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DBUILD_SHARED_LIBS=ON -DBUILD_EXAMPLES=OFF -DBUILD_TESTS=OFF \
        -DINSTALL_EXAMPLE_CODE=OFF
      cmake --build "$SRC/build" -j"$JOBS"
      cmake --install "$SRC/build"
      ;;
    *) echo "FAIL: build-deps-pinned does not build '$dep' (see DEPS_PIN scope note)" >&2; exit 1;;
  esac
done
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:$PREFIX/lib64/pkgconfig:${PKG_CONFIG_PATH:-}"
for pc in kvazaar ffnvcodec vpl; do
  if pkg-config --exists "$pc" 2>/dev/null; then
    echo "OK pkg-config $pc $(pkg-config --modversion "$pc")"
  else
    echo "note: pkg-config $pc not found in $PREFIX (only required if that dep was built)"
  fi
done
echo "OK pinned deps installed -> $PREFIX"
