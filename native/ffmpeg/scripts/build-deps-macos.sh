#!/usr/bin/env bash
# Build TongCut's pinned external FFmpeg deps for macOS from source
# (packaging slice, 2026-12-26) -- the macOS counterpart of
# build-deps-android.sh (K2). Until this landed the macOS bundle was
# native + VideoToolbox only: no libopenh264/kvazaar/libvpx/SVT-AV1
# software encoders, no Opus/MP3, no libass drawtext/subtitles
# (docs/DESKTOP_FFMPEG.md, docs/RELEASE_CHECKLIST.md gate).
#
# Usage: build-deps-macos.sh [arch] [dep...]
#   arch: arm64 | x86_64 (default: host arch). Cross builds are
#         supported (slice 15, blueprint 9.5): on an arm64 CI
#         runner, `build-deps-macos.sh x86_64` cross-compiles with
#         clang -arch + a generated meson cross file + autotools
#         --host, so CI can lipo a universal (arm64+x86_64) bundle
#         (scripts/make-universal-macos.sh). The x86_64 slice is
#         compile/link-verified + lipo-arch-asserted in CI; it is
#         NOT executed there (no Intel runner) -- execution proof
#         is the host-arch slice only.
#   deps default: freetype fribidi harfbuzz ass lame opus openh264
#                 kvazaar vpx svtav1 dav1d webp
# Installs shared libraries + pkg-config files into
#   $TC_MACOS_DEPS_ROOT/<arch>   (default third_party/deps/macos)
# which build-macos.sh consumes via TC_DEPS_PREFIX=<root> (it
# appends /<arch>) and stage-desktop.sh via
# TC_DEPS_PREFIX=<root>/<arch> (transitive otool closure, install
# names rewritten to @rpath there).
#
# Every tarball comes from DEPS_PIN.txt and is SHA-256 verified
# fail-closed before extraction -- no Homebrew codec libraries are
# linked, so the bundle never silently depends on the build
# machine's brew cellar. Licences are LGPL/BSD/ISC/MIT/FTL only
# (see DEPS_PIN.txt); no GPL/nonfree dep is built here. libass is
# built WITHOUT fontconfig and WITHOUT the CoreText system font
# provider: drawtext uses fontfile= with the bundled OFL font pack
# and subtitles uses fontsdir=, exactly like Android, so text
# rendering is identical on every platform. zlib is the macOS
# system library (build-macos.sh enables it like build-ios.sh);
# it is not rebuilt here.
#
# Requires: Xcode clang, curl, tar, meson, ninja, cmake,
# pkg-config, nasm (x86_64 libvpx/dav1d asm), python3.
# NOTE: macOS /bin/bash is 3.2 -- no associative arrays or other
# bash-4-only constructs in this script.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
PIN="$SCRIPT_DIR/../DEPS_PIN.txt"
ARCH="${1:-$(uname -m)}"
if [[ $# -gt 0 ]]; then shift; fi
DEPS="${*:-freetype fribidi harfbuzz ass lame opus openh264 kvazaar vpx svtav1 dav1d webp}"
MIN="${TC_MACOS_MIN:-13.0}"
ROOT="${TC_MACOS_DEPS_ROOT:-$REPO_ROOT/third_party/deps/macos}"
PREFIX="$ROOT/$ARCH"
WORK="${TC_DEPS_WORK:-$REPO_ROOT/third_party/deps-src-macos}"
BUILDS="$WORK/build-$ARCH"
JOBS="${TC_JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 4)}"

case "$ARCH" in
  arm64)  vpx_target=arm64-darwin20-gcc ;;
  x86_64) vpx_target=x86_64-darwin20-gcc ;;
  *) echo "ERROR: unsupported arch: $ARCH" >&2; exit 1 ;;
esac
CROSS=0
[[ "$ARCH" == "$(uname -m)" ]] || CROSS=1
echo "macOS deps arch=$ARCH host=$(uname -m) cross=$CROSS"
[[ "$(uname -s)" == "Darwin" ]] || {
  echo "ERROR: build-deps-macos.sh runs on macOS only" >&2; exit 1; }

# Fail closed on unknown dep names before any tool/fetch work.
for dep in $DEPS; do
  case "$dep" in
    freetype|fribidi|harfbuzz|ass|lame|opus|openh264|kvazaar|vpx|svtav1|dav1d|webp) ;;
    *) echo "FAIL: unknown dep '$dep'" >&2; exit 1 ;;
  esac
done

for tool in clang clang++ meson ninja cmake pkg-config curl tar lipo otool; do
  command -v "$tool" >/dev/null || {
    echo "ERROR: required tool not found: $tool" >&2; exit 1; }
done
if [[ "$ARCH" == "x86_64" ]]; then
  command -v nasm >/dev/null || {
    echo "ERROR: nasm required for x86_64 libvpx/dav1d asm" >&2; exit 1; }
fi

mkdir -p "$PREFIX/lib/pkgconfig" "$WORK" "$BUILDS"
PREFIX="$(cd "$PREFIX" && pwd)"; WORK="$(cd "$WORK" && pwd)"
BUILDS="$(cd "$BUILDS" && pwd)"

MARKER="$PREFIX/.tongcut-deps-complete"
if [[ -f "$MARKER" && "${TC_FORCE_DEPS:-0}" != "1" ]] \
   && grep -qx "deps=$DEPS" "$MARKER" && grep -qx "arch=$ARCH" "$MARKER" \
   && grep -qx "pin_sha256=$(shasum -a 256 "$PIN" | cut -d' ' -f1)" "$MARKER"; then
  echo "OK macOS deps ($ARCH) already built -> $PREFIX (TC_FORCE_DEPS=1 to rebuild)"
  exit 0
fi

# pkg-config must only see the deps prefix, never Homebrew/system
# codec libraries (a brew libass would silently change the bundle).
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
export MACOSX_DEPLOYMENT_TARGET="$MIN"

# Meson cross file (only used when CROSS=1): without it meson
# probes the build machine and can bake arm64 assumptions (and
# try to run x86_64 test programs) into an x86_64 build.
CROSS_FILE="$BUILDS/meson-cross-$ARCH.txt"
if [[ "$CROSS" == "1" ]]; then
  case "$ARCH" in
    arm64)  cpu_family=aarch64 ;;
    x86_64) cpu_family=x86_64 ;;
  esac
  cat > "$CROSS_FILE" <<EOF
[binaries]
c = ['clang', '-arch', '$ARCH', '-mmacosx-version-min=$MIN']
cpp = ['clang++', '-arch', '$ARCH', '-mmacosx-version-min=$MIN']
ar = 'ar'
strip = 'strip'
pkgconfig = 'pkg-config'
[host_machine]
system = 'darwin'
cpu_family = '$cpu_family'
cpu = '$ARCH'
endian = 'little'
[built-in options]
c_args = ['-arch', '$ARCH', '-mmacosx-version-min=$MIN']
cpp_args = ['-arch', '$ARCH', '-mmacosx-version-min=$MIN']
c_link_args = ['-arch', '$ARCH', '-mmacosx-version-min=$MIN']
cpp_link_args = ['-arch', '$ARCH', '-mmacosx-version-min=$MIN']
EOF
fi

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
  while ! { [[ -f "$file" ]] && echo "$sha  $file" | shasum -a 256 -c - >/dev/null 2>&1; }; do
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
  echo "$sha  $file" | shasum -a 256 -c -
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
  local cross_args=()
  [[ "$CROSS" == "1" ]] && cross_args=(--cross-file "$CROSS_FILE")
  meson setup "$BUILDS/$name" "$SRC" ${cross_args[@]+"${cross_args[@]}"} \
    --prefix "$PREFIX" --libdir lib \
    -Ddefault_library=shared -Dbuildtype=release \
    -Dwrap_mode=nodownload \
    -Dc_args="-arch $ARCH -mmacosx-version-min=$MIN" \
    -Dcpp_args="-arch $ARCH -mmacosx-version-min=$MIN" \
    -Dc_link_args="-arch $ARCH -mmacosx-version-min=$MIN -L$PREFIX/lib" \
    -Dcpp_link_args="-arch $ARCH -mmacosx-version-min=$MIN -L$PREFIX/lib" \
    "$@"
  meson compile -C "$BUILDS/$name" -j "$JOBS"
  meson install -C "$BUILDS/$name"
}

autotools_build() { # $1=name, rest = configure options
  local name="$1"; shift
  local host_args=()
  [[ "$CROSS" == "1" ]] && host_args=(--host="$ARCH-apple-darwin")
  rm -rf "$BUILDS/$name"; mkdir -p "$BUILDS/$name"
  (cd "$BUILDS/$name" && \
    CC="clang -arch $ARCH" CXX="clang++ -arch $ARCH" \
    CFLAGS="-fPIC -O2 -mmacosx-version-min=$MIN -I$PREFIX/include" \
    CXXFLAGS="-fPIC -O2 -mmacosx-version-min=$MIN -I$PREFIX/include" \
    LDFLAGS="-mmacosx-version-min=$MIN -L$PREFIX/lib" \
    "$SRC/configure" --prefix="$PREFIX" \
      ${host_args[@]+"${host_args[@]}"} \
      --enable-shared --disable-static --with-pic "$@")
  make -C "$BUILDS/$name" -j "$JOBS"
  make -C "$BUILDS/$name" install
}

cmake_build() { # $1=name, rest = -D options
  local name="$1"; shift
  rm -rf "$BUILDS/$name"
  # Cross: CMAKE_SYSTEM_PROCESSOR must name the TARGET arch, or
  # kvazaar/SVT-AV1/libwebp SIMD detection keys off the arm64
  # host and feeds NEON flags to an x86_64 compile (and vice
  # versa).
  local processor_args=()
  [[ "$CROSS" == "1" ]] && processor_args=(-DCMAKE_SYSTEM_PROCESSOR="$ARCH")
  cmake -S "$SRC" -B "$BUILDS/$name" -G Ninja \
    ${processor_args[@]+"${processor_args[@]}"} \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=ON \
    -DCMAKE_OSX_ARCHITECTURES="$ARCH" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN" \
    -DCMAKE_PREFIX_PATH="$PREFIX" \
    -DCMAKE_C_FLAGS="-fPIC -O2 -I$PREFIX/include" \
    -DCMAKE_CXX_FLAGS="-fPIC -O2 -I$PREFIX/include" \
    -DCMAKE_SHARED_LINKER_FLAGS="-L$PREFIX/lib" \
    -DCMAKE_EXE_LINKER_FLAGS="-L$PREFIX/lib" \
    "$@"
  cmake --build "$BUILDS/$name" -j "$JOBS"
  cmake --install "$BUILDS/$name"
}

for dep in $DEPS; do
  fetch "$dep"
  case "$dep" in
    freetype)
      # No harfbuzz yet (circular), no png/brotli/bzip2/zlib: text
      # rendering needs none of them (same as Android).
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
        -Dintrospection=disabled -Ddocs=disabled -Dutilities=disabled \
        -Dcoretext=disabled
      ;;
    ass)
      # No fontconfig, no CoreText system font provider, no asm
      # (portable, deterministic; same rendering as Android).
      autotools_build ass --disable-fontconfig --disable-asm \
        --disable-require-system-font-provider
      ;;
    lame)
      # ld64 rejects lame's exported-symbols entry for
      # lame_init_old (symbol not defined in this configuration;
      # same issue Android's lld hit in K2); drop that one export
      # line from the extracted source before building.
      for sym in "$SRC"/include/*.sym; do
        [[ -f "$sym" ]] && perl -i -ne 'print unless /^lame_init_old$/' "$sym"
      done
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
        CC="clang -arch $ARCH" CXX="clang++ -arch $ARCH" \
        CFLAGS="-fPIC -O2 -mmacosx-version-min=$MIN" \
        CXXFLAGS="-fPIC -O2 -mmacosx-version-min=$MIN" \
        LDFLAGS="-mmacosx-version-min=$MIN" \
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
    *)
      echo "FAIL: build-deps-macos does not build '$dep'" >&2; exit 1 ;;
  esac
done

# --- fail-closed verification ---------------------------------------
# Every library FFmpeg/stage-desktop.sh will look for must exist, be
# a Mach-O for this arch, and resolve through pkg-config.
pc_name() {
  case "$1" in
    freetype) echo freetype2 ;; fribidi) echo fribidi ;;
    harfbuzz) echo harfbuzz ;; ass) echo libass ;;
    opus) echo opus ;; openh264) echo openh264 ;;
    kvazaar) echo kvazaar ;; vpx) echo vpx ;;
    svtav1) echo SvtAv1Enc ;; dav1d) echo dav1d ;;
    webp) echo libwebp ;; *) echo "" ;;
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
    *) echo "" ;;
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
  for candidate in "$PREFIX/lib/$lib.dylib" "$PREFIX/lib/$lib".*.dylib; do
    [[ -f "$candidate" && ! -L "$candidate" ]] && { found="$candidate"; break; }
  done
  if [[ -z "$found" ]]; then
    echo "FAIL: $lib.dylib not installed under $PREFIX/lib" >&2
    ls -la "$PREFIX/lib" >&2 || true
    fail=1; continue
  fi
  archs="$(lipo -archs "$found" 2>/dev/null || echo unknown)"
  case " $archs " in
    *" $ARCH "*) echo "OK $found ($archs)" ;;
    *) echo "FAIL: $found archs '$archs' != $ARCH" >&2; fail=1 ;;
  esac
done
[[ $fail -eq 0 ]] || { echo "ERROR: macOS deps verification failed" >&2; exit 1; }

{
  echo "arch=$ARCH"
  echo "deps=$DEPS"
  echo "min_macos=$MIN"
  echo "pin_sha256=$(shasum -a 256 "$PIN" | cut -d' ' -f1)"
  (cd "$PREFIX/lib" && find . -maxdepth 1 -name "*.dylib" -type f \
    -exec shasum -a 256 {} + | sort -k2)
} > "$MARKER"
echo "OK macOS deps ($ARCH: $DEPS) -> $PREFIX"
ls -la "$PREFIX/lib"
