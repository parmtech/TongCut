#!/usr/bin/env bash
# Windows LGPL-clean FFmpeg build (J3), run under MSYS2 UCRT64.
# Toolchain decision (J3): MinGW-w64 GCC/UCRT64 is the proven CI path
# (MSYS2 packages for opus/lame/vpx/openh264/svtav1/dav1d/ass/webp/
# zlib/amf-headers, exact versions recorded in the CI artifact;
# kvazaar/nv-codec-headers/libvpl built from DEPS_PIN.txt by
# build-deps-pinned.sh into TC_DEPS_PREFIX). UCRT is the same C
# runtime MSVC/Flutter Windows uses; FFmpeg DLLs are consumed via the
# C ABI. TC_WIN_TOOLCHAIN=msvc keeps the old MSVC configure available
# for a future vcpkg deps prefix, but it is NOT the CI-proven path.
# HW encode: MediaFoundation + D3D11VA always; NVENC/QSV/AMF opt-in
# via TC_WIN_NVENC=1 / TC_WIN_QSV=1 / TC_WIN_AMF=1 (MIT headers;
# NVENC/QSV from the pinned deps prefix, AMF from MSYS2 amf-headers).
# Compiling those encoders in is not hardware proof: trial-encode on
# a GPU host is still required (probe-encoders.sh records FAIL/ABSENT
# honestly on GPU-less CI runners).
# DLLs ship beside the exe (LGPL relinkable), Authenticode-signed.
set -euo pipefail
source "$(dirname "$0")/common.sh"
tc_parse_args "$@"
: "${TC_DEPS:=opus lame vpx openh264 svtav1 dav1d kvazaar ass webp zlib}"
export TC_EXPECT_CONFIG="CONFIG_H264_MF_ENCODER CONFIG_HEVC_MF_ENCODER"
# MSYS2 pkg-config search paths (UCRT64 first, then MINGW64).
for d in /ucrt64/lib/pkgconfig /mingw64/lib/pkgconfig; do
  [[ -d "$d" ]] && export PKG_CONFIG_PATH="$d:${PKG_CONFIG_PATH:-}"
done
# Native w32threads instead of pthreads: no winpthread DLL to ship,
# and UCRT64 pthreads detection fails in FFmpeg configure (J3 CI).
flags=(--target-os=mingw32 --arch=x86_64
       --disable-pthreads --enable-w32threads
       --enable-mediafoundation --enable-d3d11va
       --enable-encoder=h264_mf,hevc_mf,av1_mf)
if [[ "${TC_WIN_TOOLCHAIN:-mingw}" == "msvc" ]]; then
  flags+=(--toolchain=msvc)
fi
if [[ "${TC_WIN_NVENC:-0}" == "1" ]]; then
  # --disable-autodetect (common.sh) means ffnvcodec must be enabled
  # explicitly or nvenc's dependency check fails (J3 CI finding).
  flags+=(--enable-ffnvcodec --enable-nvenc --enable-encoder=h264_nvenc,hevc_nvenc,av1_nvenc)
  TC_EXPECT_CONFIG="$TC_EXPECT_CONFIG CONFIG_H264_NVENC_ENCODER CONFIG_HEVC_NVENC_ENCODER"
fi
if [[ "${TC_WIN_QSV:-0}" == "1" ]]; then
  flags+=(--enable-libvpl --enable-encoder=h264_qsv,hevc_qsv,vp9_qsv,av1_qsv)
  TC_EXPECT_CONFIG="$TC_EXPECT_CONFIG CONFIG_H264_QSV_ENCODER CONFIG_HEVC_QSV_ENCODER"
fi
if [[ "${TC_WIN_AMF:-0}" == "1" ]]; then
  flags+=(--enable-amf --enable-encoder=h264_amf,hevc_amf,av1_amf)
  TC_EXPECT_CONFIG="$TC_EXPECT_CONFIG CONFIG_H264_AMF_ENCODER CONFIG_HEVC_AMF_ENCODER"
  # AMF is header-only with no pkg-config file: point configure at the
  # first include dir that actually has the headers, fail closed if none.
  amf_inc=""
  for d in "${TC_DEPS_PREFIX:-}/include" /ucrt64/include /mingw64/include; do
    [[ -f "$d/AMF/core/Factory.h" ]] && { amf_inc="$d"; break; }
  done
  if [[ -z "$amf_inc" && "${TC_DRY_RUN:-0}" != "1" ]]; then
    tc_die "TC_WIN_AMF=1 but AMF headers not found (install MSYS2 amf-headers or set TC_DEPS_PREFIX)"
  fi
  [[ -n "$amf_inc" ]] && export TC_EXTRA_CFLAGS="-I$amf_inc ${TC_EXTRA_CFLAGS:-}"
fi
tc_configure_and_build "windows-x64" "${flags[@]}"
