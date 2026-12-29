#!/usr/bin/env bash
# Build TongCut's pinned external FFmpeg deps for Linux from source
# (slice 15, blueprint 9.6) -- the Linux counterpart of
# build-deps-macos.sh / build-deps-android.sh. Until this landed,
# Linux CI linked distro -dev packages (libopus-dev, libvpx-dev,
# ...) whose versions could differ from DEPS_PIN.txt; the shipped
# Linux bundle must not silently depend on the build machine's
# distro codec libraries.
#
# Usage: build-deps-linux.sh [dep...]
#   deps default: freetype fribidi harfbuzz ass lame opus openh264
#                 kvazaar vpx svtav1 dav1d webp zlib
# Installs shared libraries + pkg-config files into
#   $TC_LINUX_DEPS_PREFIX (default third_party/deps/linux)
# Consume it with:
#   TC_DEPS_PREFIX=<prefix> \
#   TC_EXTRA_CFLAGS=-I<prefix>/include \
#   TC_EXTRA_LDFLAGS="-L<prefix>/lib -Wl,-rpath-link,<prefix>/lib" \
#     scripts/build-linux.sh ...
# (lame ships no .pc file, hence the include/lib paths; rpath-link
# lets the linker resolve transitive dep libraries at link time.
# stage-desktop.sh copies the closure into the bundle and rewrites
# rpaths to $ORIGIN, so no build-machine path ships.)
#
# Every tarball comes from DEPS_PIN.txt and is SHA-256 verified
# fail-closed before extraction. Licences are LGPL/BSD/ISC/MIT/FTL/
# zlib only; no GPL/nonfree dep is built here. libass is built
# WITHOUT fontconfig: drawtext uses fontfile= with the bundled OFL
# font pack and subtitles uses fontsdir=, exactly like Android/
# macOS, so text rendering is identical on every platform.
#
# Documented exceptions -- NOT built from pinned sources, by
# design (docs/PACKAGING_CI_DEPTH.md):
#   * libva/libdrm (VAAPI): these are the host GPU-driver interface;
#     the driver itself must come from the user's system, and
#     bundling a pinned libva would not remove that dependency.
#     CI installs libva-dev/libdrm-dev, stage-desktop.sh bundles
#     the .so closure so the binary still starts without a VAAPI
#     stack, and the encode trial stays recorded-not-required on
#     GPU-less runners.
#   * glibc/libstdc++/GTK/X11 (app shell): OS libraries, never
#     bundled (stage-desktop.sh system-lib list).
#   * aom, nv-codec-headers, libvpl, amf-headers: not in the Linux
#     default dep set (SVT-AV1 encodes AV1, dav1d decodes it;
#     NVENC/QSV stay opt-in via build-deps-pinned.sh).
#
# Requires: cc/c++, curl, tar, meson, ninja, cmake, pkg-config,
# nasm (x86_64 libvpx/dav1d/SVT-AV1 asm), python3.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
PIN="$SCRIPT_DIR/../DEPS_PIN.txt"
DEPS="${*:-freetype fribidi harfbuzz ass lame opus openh264 kvazaar vpx svtav1 dav1d webp zlib}"
PREFIX="${TC_LINUX_DEPS_PREFIX:-$REPO_ROOT/third_party/deps/linux}"
WORK="${TC_DEPS_WORK:-$REPO_ROOT/third_party/deps-src-linux}"
BUILDS="$WORK/build"
JOBS="${TC_JOBS:-$(nproc 2>/dev/null || echo 4)}"
ARCH="$(uname -m)"

case "$ARCH" in
  x86_64)  vpx_target=x86_64-linux-gcc ;;
  aarch64) vpx_target=arm64-linux-gcc ;;
  *) echo "ERROR: unsupported arch: $ARCH" >&2; exit 1 ;;
esac
[[ "$(uname -s)" == "Linux" ]] || {
  echo "ERROR: build-deps-linux.sh runs on Linux only" >&2; exit 1; }

# Fail closed on unknown dep names before any tool/fetch work.
for dep in $DEPS; do
  case "$dep" in
    freetype|fribidi|harfbuzz|ass|lame|opus|openh264|kvazaar|vpx|svtav1|dav1d|webp|zlib) ;;
    *) echo "FAIL: unknown dep '$dep'" >&2; exit 1 ;;
  esac
done

for tool in cc c++ meson ninja cmake pkg-config curl tar; do
  command -v "$tool" >/dev/null || {
    echo "ERROR: required tool not found: $tool" >&2; exit 1; }
done
if [[ "$ARCH" == "x86_64" ]]; then
  command -v nasm >/dev/null || {
    echo "ERROR: nasm required for x86_64 libvpx/dav1d/SVT-AV1 asm" >&2
    exit 1; }
fi

mkdir -p "$PREFIX/lib/pkgconfig" "$WORK" "$BUILDS"
PREFIX="$(cd "$PREFIX" && pwd)"; WORK="$(cd "$WORK" && pwd)"
BUILDS="$(cd "$BUILDS" && pwd)"

MARKER="$PREFIX/.tongcut-deps-complete"
if [[ -f "$MARKER" && "${TC_FORCE_DEPS:-0}" != "1" ]] \
   && grep -qx "deps=$DEPS" "$MARKER" \
   && grep -qx "arch=$ARCH" "$MARKER" \
   && grep -qx "pin_sha256=$(sha256sum "$PIN" | cut -d' ' -f1)" "$MARKER"; then
  echo "OK Linux deps ($ARCH) already built -> $PREFIX (TC_FORCE_DEPS=1 to rebuild)"
  exit 0
fi

# pkg-config must only see the deps prefix while building deps, so
# a distro -dev package on the build machine can never silently
# satisfy (and change) a pinned dep.
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"

fetch() { # $1=name -> sets SRC, verifies pin hash fail-closed
  local name="$1" row version url sha file
  row="$(grep -E "^${name}\|" "$PIN" | tr -d '\r')" || {
    echo "FAIL: $name not in DEPS_PIN.txt" >&2; exit 1; }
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

meson_build() { # $1=name, rest = -D options
  local name="$1"; shift
  rm -rf "$BUILDS/$name"
  meson setup "$BUILDS/$name" "$SRC" \
    --prefix "$PREFIX" --libdir lib \
    -Ddefault_library=shared -Dbuildtype=release \
    -Dwrap_mode=nodownload \
    -Dc_args="-fPIC -O2 -I$PREFIX/include" \
    -Dcpp_args="-fPIC -O2 -I$PREFIX/include" \
    -Dc_link_args="-L$PREFIX/lib -Wl,-rpath-link,$PREFIX/lib" \
    -Dcpp_link_args="-L$PREFIX/lib -Wl,-rpath-link,$PREFIX/lib" \
    "$@"
  meson compile -C "$BUILDS/$name" -j "$JOBS"
  meson install -C "$BUILDS/$name"
}

autotools_build() { # $1=name, rest = configure options
  local name="$1"; shift
  rm -rf "$BUILDS/$name"; mkdir -p "$BUILDS/$name"
  (cd "$BUILDS/$name" && \
    CFLAGS="-fPIC -O2 -I$PREFIX/include" \
    CXXFLAGS="-fPIC -O2 -I$PREFIX/include" \
    LDFLAGS="-L$PREFIX/lib -Wl,-rpath-link,$PREFIX/lib" \
    "$SRC/configure" --prefix="$PREFIX" \
      --enable-shared --disable-static --with-pic "$@")
  make -C "$BUILDS/$name" -j "$JOBS"
  make -C "$BUILDS/$name" install
}

cmake_build() { # $1=name, rest = -D options
  local name="$1"; shift
  rm -rf "$BUILDS/$name"
  cmake -S "$SRC" -B "$BUILDS/$name" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=ON \
    -DCMAKE_PREFIX_PATH="$PREFIX" \
    -DCMAKE_C_FLAGS="-fPIC -O2 -I$PREFIX/include" \
    -DCMAKE_CXX_FLAGS="-fPIC -O2 -I$PREFIX/include" \
    -DCMAKE_SHARED_LINKER_FLAGS="-L$PREFIX/lib -Wl,-rpath-link,$PREFIX/lib" \
    -DCMAKE_EXE_LINKER_FLAGS="-L$PREFIX/lib -Wl,-rpath-link,$PREFIX/lib" \
    "$@"
  cmake --build "$BUILDS/$name" -j "$JOBS"
  cmake --install "$BUILDS/$name"
}

for dep in $DEPS; do
  fetch "$dep"
  case "$dep" in
    freetype)
      # No harfbuzz yet (circular), no png/brotli/bzip2/zlib: text
      # rendering needs none of them (same as Android/macOS).
      meson_build freetype -Dzlib=disabled -Dbzip2=disabled \
        -Dpng=disabled -Dharfbuzz=disabled -Dbrotli=disabled
      ;;
    fribidi)
      meson_build fribidi -Ddocs=false -Dbin=false -Dtests=false
      ;;
    harfbuzz)
      meson_build harfbuzz -Dfreetype=enabled -Dglib=disabled \
        -Dgobject=disabled -Dcairo=disabled -Dicu=disabled \
        -Dgraphite2=disabled -Dtests=disabled \
        -Dintrospection=disabled -Ddocs=disabled -Dutilities=disabled
      ;;
    ass)
      # No fontconfig, no asm (portable, deterministic; same
      # rendering as Android/macOS).
      autotools_build ass --disable-fontconfig --disable-asm \
        --disable-require-system-font-provider
      ;;
    lame)
      autotools_build lame --disable-frontend --disable-nasm
      ;;
    opus)
      autotools_build opus --disable-extra-programs --disable-doc
      ;;
    openh264)
      meson_build openh264 -Dtests=disabled
      ;;
    kvazaar)
      cmake_build kvazaar -DBUILD_TESTS=OFF
      ;;
    vpx)
      rm -rf "$BUILDS/vpx"; mkdir -p "$BUILDS/vpx"
      (cd "$BUILDS/vpx" && \
        CFLAGS="-fPIC -O2" CXXFLAGS="-fPIC -O2" \
        "$SRC/configure" --target="$vpx_target" --prefix="$PREFIX" \
          --enable-shared --disable-static \
          --enable-vp9-encoder --enable-vp9-decoder \
          --disable-vp8-encoder --disable-examples --disable-tools \
          --disable-docs --disable-unit-tests)
      make -C "$BUILDS/vpx" -j "$JOBS"
      make -C "$BUILDS/vpx" install
      ;;
    svtav1)
      cmake_build svtav1 -DBUILD_APPS=OFF -DBUILD_TESTING=OFF
      ;;
    dav1d)
      meson_build dav1d -Denable_tools=false -Denable_tests=false
      ;;
    webp)
      cmake_build webp \
        -DWEBP_BUILD_ANIM_UTILS=OFF -DWEBP_BUILD_CWEBP=OFF \
        -DWEBP_BUILD_DWEBP=OFF -DWEBP_BUILD_GIF2WEBP=OFF \
        -DWEBP_BUILD_IMG2WEBP=OFF -DWEBP_BUILD_VWEBP=OFF \
        -DWEBP_BUILD_WEBPINFO=OFF -DWEBP_BUILD_WEBPMUX=OFF \
        -DWEBP_BUILD_EXTRAS=OFF
      ;;
    zlib)
      cmake_build zlib -DZLIB_BUILD_EXAMPLES=OFF
      # zlib's CMake installs zlib.pc under share/pkgconfig;
      # FFmpeg/pkg-config here search lib/pkgconfig only.
      if [[ -f "$PREFIX/share/pkgconfig/zlib.pc" ]]; then
        cp "$PREFIX/share/pkgconfig/zlib.pc" \
          "$PREFIX/lib/pkgconfig/zlib.pc"
      fi
      ;;
    *)
      echo "FAIL: build-deps-linux does not build '$dep'" >&2; exit 1 ;;
  esac
done

# --- fail-closed verification ---------------------------------------
# Every library FFmpeg/stage-desktop.sh will look for must exist, be
# an ELF shared object, and resolve through pkg-config from the
# prefix only.
pc_name() {
  case "$1" in
    freetype) echo freetype2 ;; fribidi) echo fribidi ;;
    harfbuzz) echo harfbuzz ;; ass) echo libass ;;
    opus) echo opus ;; openh264) echo openh264 ;;
    kvazaar) echo kvazaar ;; vpx) echo vpx ;;
    svtav1) echo SvtAv1Enc ;; dav1d) echo dav1d ;;
    webp) echo libwebp ;; zlib) echo zlib ;; *) echo "" ;;
  esac
}
lib_name() {
  case "$1" in
    freetype) echo libfreetype ;; fribidi) echo libfribidi ;;
    harfbuzz) echo libharfbuzz ;; ass) echo libass ;;
    lame) echo libmp3lame ;; opus) echo libopus ;;
    openh264) echo libopenh264 ;; kvazaar) echo libkvazaar ;;
    vpx) echo libvpx ;; svtav1) echo libSvtAv1Enc ;;
    dav1d) echo libdav1d ;; webp) echo libwebp ;;
    zlib) echo libz ;; *) echo "" ;;
  esac
}
fail=0
for dep in $DEPS; do
  pc="$(pc_name "$dep")"; lib="$(lib_name "$dep")"
  if [[ -n "$pc" ]]; then
    if pkg-config --exists "$pc"; then
      echo "OK pkg-config $pc $(pkg-config --modversion "$pc")"
    else
      echo "FAIL: pkg-config $pc not found in $PREFIX" >&2; fail=1
    fi
  fi
  found=""
  for candidate in "$PREFIX/lib/$lib.so" "$PREFIX/lib/$lib".so.*; do
    [[ -f "$candidate" && ! -L "$candidate" ]] && { found="$candidate"; break; }
  done
  if [[ -z "$found" ]]; then
    echo "FAIL: $lib.so not installed under $PREFIX/lib" >&2
    ls -la "$PREFIX/lib" >&2 || true
    fail=1; continue
  fi
  if head -c 4 "$found" | grep -q "$(printf '\177ELF')"; then
    echo "OK $found (ELF)"
  else
    echo "FAIL: $found is not an ELF shared object" >&2; fail=1
  fi
done
[[ $fail -eq 0 ]] || { echo "ERROR: Linux deps verification failed" >&2; exit 1; }

{
  echo "arch=$ARCH"
  echo "deps=$DEPS"
  echo "pin_sha256=$(sha256sum "$PIN" | cut -d' ' -f1)"
  (cd "$PREFIX/lib" && find . -maxdepth 1 -name "*.so*" -type f \
    -exec sha256sum {} + | sort -k2)
} > "$MARKER"
echo "OK Linux deps ($ARCH: $DEPS) -> $PREFIX"
ls -la "$PREFIX/lib"
