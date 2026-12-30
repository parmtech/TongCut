#!/usr/bin/env bash
# Cross-build TongCut's pinned external FFmpeg deps for Android (K2).
#
# Usage: build-deps-android.sh <abi> [dep...]
#   abi: arm64-v8a (shipped) | x86_64 (emulator proof)
#   deps default: freetype fribidi harfbuzz ass lame opus openh264
#                 kvazaar vpx svtav1
# Installs shared libraries + pkg-config files into
#   $TC_ANDROID_DEPS_ROOT/<abi>   (default third_party/deps/android)
# which build-android.sh consumes via TC_DEPS_PREFIX=<root> (it
# appends /<abi>) and stage-android.sh via TC_DEPS_PREFIX=<root>/<abi>.
#
# Every tarball comes from DEPS_PIN.txt and is SHA-256 verified
# fail-closed before extraction. Licences are LGPL/BSD/ISC/MIT/FTL
# only (see DEPS_PIN.txt); no GPL/nonfree dep is built here.
# libass is built WITHOUT fontconfig: drawtext uses fontfile= with
# the bundled OFL font pack and subtitles uses fontsdir=, so no
# fontconfig/expat chain ships and rendering is identical on every
# device. Shared libraries only, 16 KB max-page-size for Android
# 15+ devices, C++ deps link libstdc++ statically so no
# libc++_shared.so has to be staged.
#
# Requires: ANDROID_NDK_HOME (r27+), curl, tar, meson, ninja, cmake,
# pkg-config, nasm (x86_64 libvpx asm), python3.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
PIN="$SCRIPT_DIR/../DEPS_PIN.txt"
ABI="${1:?usage: build-deps-android.sh <abi> [dep...]}"; shift || true
DEPS="${*:-freetype fribidi harfbuzz ass lame opus openh264 kvazaar vpx svtav1}"
API="${TC_ANDROID_API:-26}"
ROOT="${TC_ANDROID_DEPS_ROOT:-$REPO_ROOT/third_party/deps/android}"
PREFIX="$ROOT/$ABI"
WORK="${TC_DEPS_WORK:-$REPO_ROOT/third_party/deps-src-android}"
BUILDS="$WORK/build-$ABI"
JOBS="${TC_JOBS:-$(nproc 2>/dev/null || echo 4)}"

case "$ABI" in
  arm64-v8a) triple=aarch64-linux-android; cpu_family=aarch64; vpx_target=arm64-android-gcc ;;
  x86_64)    triple=x86_64-linux-android;  cpu_family=x86_64;  vpx_target=x86_64-android-gcc ;;
  *) echo "ERROR: unsupported ABI: $ABI" >&2; exit 1 ;;
esac

[[ -n "${ANDROID_NDK_HOME:-}" ]] || {
  echo "ERROR: ANDROID_NDK_HOME not set (pinned NDK r27+ required)" >&2; exit 1; }
NDK="$ANDROID_NDK_HOME"
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
[[ -d "$TOOLCHAIN" ]] || TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/darwin-x86_64"
CC="$TOOLCHAIN/bin/${triple}${API}-clang"
CXX="${CC}++"
SYSROOT="$TOOLCHAIN/sysroot"
for tool in "$CC" "$CXX" meson ninja cmake pkg-config curl tar; do
  command -v "$tool" >/dev/null || [[ -x "$tool" ]] || {
    echo "ERROR: required tool not found: $tool" >&2; exit 1; }
done

mkdir -p "$PREFIX/lib/pkgconfig" "$WORK" "$BUILDS"
PREFIX="$(cd "$PREFIX" && pwd)"; WORK="$(cd "$WORK" && pwd)"
BUILDS="$(cd "$BUILDS" && pwd)"

MARKER="$PREFIX/.tongcut-deps-complete"
if [[ -f "$MARKER" && "${TC_FORCE_DEPS:-0}" != "1" ]] \
   && grep -qx "deps=$DEPS" "$MARKER" && grep -qx "abi=$ABI" "$MARKER"; then
  echo "OK Android deps ($ABI) already built -> $PREFIX (TC_FORCE_DEPS=1 to rebuild)"
  exit 0
fi

# pkg-config must only see the cross prefix, never host libraries.
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR=""
PAGE="-Wl,-z,max-page-size=16384"

fetch() { # $1=name -> sets SRC, verifies pin hash fail-closed
  local name="$1" row version url sha file
  row="$(grep -E "^${name}\\|" "$PIN" | tr -d '\r')" || {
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

# Meson cross file shared by freetype/fribidi/harfbuzz/openh264.
CROSS="$BUILDS/meson-cross.ini"
cat > "$CROSS" <<EOF
[binaries]
c = '$CC'
cpp = '$CXX'
ar = '$TOOLCHAIN/bin/llvm-ar'
strip = '$TOOLCHAIN/bin/llvm-strip'
pkg-config = 'pkg-config'

[host_machine]
system = 'android'
cpu_family = '$cpu_family'
cpu = '$cpu_family'
endian = 'little'

[properties]
# No sys_root: the NDK clang wrappers already carry --sysroot, and
# meson would prepend it to pkg-config include paths from the deps
# prefix (breaking freetype2/harfbuzz header lookup).
pkg_config_path = ['$PREFIX/lib/pkgconfig']

[built-in options]
c_args = ['-fPIC', '-O2']
cpp_args = ['-fPIC', '-O2']
c_link_args = ['$PAGE', '-L$PREFIX/lib']
cpp_link_args = ['$PAGE', '-L$PREFIX/lib', '-static-libstdc++']
default_library = 'shared'
buildtype = 'release'
b_lundef = false
wrap_mode = 'nodownload'
EOF

meson_build() { # $1=name, rest = -D options
  local name="$1"; shift
  rm -rf "$BUILDS/$name"
  meson setup "$BUILDS/$name" "$SRC" --cross-file "$CROSS" \
    --prefix "$PREFIX" --libdir lib "$@"
  meson compile -C "$BUILDS/$name" -j "$JOBS"
  meson install -C "$BUILDS/$name"
}

autotools_build() { # $1=name, rest = configure options
  local name="$1"; shift
  rm -rf "$BUILDS/$name"; mkdir -p "$BUILDS/$name"
  (cd "$BUILDS/$name" && \
    CC="$CC" CXX="$CXX" \
    AR="$TOOLCHAIN/bin/llvm-ar" RANLIB="$TOOLCHAIN/bin/llvm-ranlib" \
    STRIP="$TOOLCHAIN/bin/llvm-strip" \
    CFLAGS="-fPIC -O2 -I$PREFIX/include" \
    CXXFLAGS="-fPIC -O2 -I$PREFIX/include" \
    LDFLAGS="$PAGE -L$PREFIX/lib" \
    "$SRC/configure" --host="$triple" --prefix="$PREFIX" \
      --enable-shared --disable-static --with-pic "$@")
  make -C "$BUILDS/$name" -j "$JOBS"
  make -C "$BUILDS/$name" install
}

# Threads cache seeds: Android pthread lives in libc, but CMake's
# FindThreads probe fails under the NDK toolchain (kvazaar), so
# declare the (true) result instead of probing.
cmake_build() { # $1=name, rest = -D options
  local name="$1"; shift
  rm -rf "$BUILDS/$name"
  cmake -S "$SRC" -B "$BUILDS/$name" -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI="$ABI" -DANDROID_PLATFORM="android-$API" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=ON \
    -DCMAKE_C_FLAGS="-fPIC -O2 -I$PREFIX/include" \
    -DCMAKE_CXX_FLAGS="-fPIC -O2 -I$PREFIX/include" \
    -DCMAKE_SHARED_LINKER_FLAGS="$PAGE -L$PREFIX/lib" \
    -DCMAKE_EXE_LINKER_FLAGS="$PAGE -L$PREFIX/lib" \
    -DCMAKE_FIND_ROOT_PATH="$PREFIX" \
    -DCMAKE_THREAD_LIBS_INIT="" -DCMAKE_HAVE_THREADS_LIBRARY=TRUE \
    -DCMAKE_USE_PTHREADS_INIT=TRUE -DCMAKE_USE_WIN32_THREADS_INIT=FALSE \
    "$@"
  cmake --build "$BUILDS/$name" -j "$JOBS"
  cmake --install "$BUILDS/$name"
}

for dep in $DEPS; do
  fetch "$dep"
  case "$dep" in
    freetype)
      # No harfbuzz yet (circular), no png/brotli/bzip2/zlib: text
      # rendering needs none of them and each would be another
      # licence + staging entry.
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
      # No fontconfig (see header), no asm (portable, deterministic).
      autotools_build ass --disable-fontconfig --disable-asm \
        --disable-require-system-font-provider
      ;;
    lame)
      # lld rejects lame's version script entry for lame_init_old
      # (symbol not defined in this configuration); drop that one
      # export line from the extracted source before building.
      grep -rl '^lame_init_old$' "$SRC" --include='*.sym' \
        | xargs -r sed -i '/^lame_init_old$/d'
      autotools_build lame --disable-frontend --disable-nasm
      ;;
    opus)
      autotools_build opus --disable-extra-programs --disable-doc
      ;;
    openh264)
      meson_build openh264 -Dtests=disabled
      ;;
    kvazaar)
      # CMake FindThreads cannot probe pthread under the NDK
      # toolchain (pthread is in Android libc, there is no
      # libpthread); replace the probe with an interface target
      # carrying -pthread, which Android clang accepts.
      perl -0pi -e 's/find_package\(Threads REQUIRED\)/add_library(Threads::Threads INTERFACE IMPORTED)\n  target_compile_options(Threads::Threads INTERFACE -pthread)/' \
        "$SRC/CMakeLists.txt"
      grep -q 'Threads::Threads INTERFACE' "$SRC/CMakeLists.txt" || {
        echo "FAIL: kvazaar Threads patch did not apply" >&2; exit 1; }
      # Kvazaar adds -Wa,-muse-unaligned-vector-move on every
      # non-MSVC/Linux/Apple target; Android clang rejects it.
      sed -i 's/NOT MSVC AND NOT LINUX AND NOT APPLE/NOT MSVC AND NOT LINUX AND NOT APPLE AND NOT ANDROID/' \
        "$SRC/CMakeLists.txt"
      cmake_build kvazaar -DBUILD_TESTS=OFF
      ;;
    vpx)
      # libvpx configure refuses --enable-shared on Android even
      # though its generic ELF shared-lib rule works there; add
      # android to the supported list (we ship shared libs only).
      sed -i 's/linux|os2|solaris|darwin\*|iphonesimulator\*)/linux|android|os2|solaris|darwin*|iphonesimulator*)/' \
        "$SRC/configure"
      grep -q 'linux|android|os2' "$SRC/configure" || {
        echo "FAIL: libvpx shared-on-Android patch did not apply" >&2; exit 1; }
      rm -rf "$BUILDS/vpx"; mkdir -p "$BUILDS/vpx"
      vpx_extra=()
      [[ "$ABI" == "x86_64" ]] && vpx_extra+=(--as=nasm)
      (cd "$BUILDS/vpx" && \
        CC="$CC" CXX="$CXX" \
        AR="$TOOLCHAIN/bin/llvm-ar" RANLIB="$TOOLCHAIN/bin/llvm-ranlib" \
        STRIP="$TOOLCHAIN/bin/llvm-strip" \
        CFLAGS="-fPIC -O2" CXXFLAGS="-fPIC -O2" LDFLAGS="$PAGE" \
        "$SRC/configure" --target="$vpx_target" --prefix="$PREFIX" \
          --enable-shared --disable-static \
          --enable-vp9-encoder --enable-vp9-decoder \
          --disable-vp8-encoder --disable-examples --disable-tools \
          --disable-docs --disable-unit-tests \
          "${vpx_extra[@]+${vpx_extra[@]}}")
      make -C "$BUILDS/vpx" -j "$JOBS"
      make -C "$BUILDS/vpx" install
      ;;
    svtav1)
      cmake_build svtav1 -DBUILD_APPS=OFF -DBUILD_TESTING=OFF
      ;;
    *)
      echo "FAIL: build-deps-android does not build '$dep'" >&2; exit 1 ;;
  esac
done

# --- fail-closed verification ---------------------------------------
# Every library FFmpeg/stage-android.sh will look for must exist, be
# an ELF for this ABI, and resolve through pkg-config.
declare -A PC=( [freetype]=freetype2 [fribidi]=fribidi \
  [harfbuzz]=harfbuzz [ass]=libass [opus]=opus \
  [openh264]=openh264 [kvazaar]=kvazaar [vpx]=vpx [svtav1]=SvtAv1Enc )
declare -A LIB=( [freetype]=libfreetype [fribidi]=libfribidi \
  [harfbuzz]=libharfbuzz [ass]=libass [lame]=libmp3lame \
  [opus]=libopus [openh264]=libopenh264 [kvazaar]=libkvazaar \
  [vpx]=libvpx [svtav1]=libSvtAv1Enc )
fail=0
for dep in $DEPS; do
  pc="${PC[$dep]:-}"; lib="${LIB[$dep]:-}"
  if [[ -n "$pc" ]]; then
    if pkg-config --exists "$pc"; then
      echo "OK pkg-config $pc $(pkg-config --modversion "$pc")"
    else
      echo "FAIL: pkg-config $pc not found in $PREFIX" >&2; fail=1
    fi
  fi
  found=""
  for candidate in "$PREFIX/lib/$lib.so" "$PREFIX/lib/$lib.so".* \
                   "$PREFIX/lib64/$lib.so" "$PREFIX/lib64/$lib.so".*; do
    [[ -f "$candidate" && ! -L "$candidate" ]] && { found="$candidate"; break; }
  done
  if [[ -z "$found" ]]; then
    echo "FAIL: $lib.so not installed under $PREFIX/lib" >&2
    ls -la "$PREFIX/lib" "$PREFIX/lib64" 2>/dev/null >&2 || true
    fail=1; continue
  fi
  machine="$(readelf -h "$found" | sed -n 's/.*Machine:[[:space:]]*//p')"
  case "$ABI:$machine" in
    arm64-v8a:*AArch64*|x86_64:*X86-64*) echo "OK $found ($machine)" ;;
    *) echo "FAIL: $found machine '$machine' != ABI $ABI" >&2; fail=1 ;;
  esac
done
[[ $fail -eq 0 ]] || { echo "ERROR: Android deps verification failed" >&2; exit 1; }

{
  echo "abi=$ABI"
  echo "deps=$DEPS"
  echo "api=$API"
  (cd "$PREFIX/lib" && find . -maxdepth 1 -name "*.so*" -type f -exec sha256sum {} + | sort -k2)
} > "$MARKER"
echo "OK Android deps ($ABI: $DEPS) -> $PREFIX"
ls -la "$PREFIX/lib"
