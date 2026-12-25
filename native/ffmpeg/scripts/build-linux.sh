#!/usr/bin/env bash
# Linux LGPL-clean FFmpeg build (I3). x86_64/aarch64 shared libs.
# HW encode: VAAPI (default if libva present), V4L2-M2M (ARM SoCs).
# NVENC/QSV are opt-in: TC_LINUX_NVENC=1 (nv-codec-headers, MIT) /
# TC_LINUX_QSV=1 (libvpl, MIT) -- headers must be in TC_DEPS_PREFIX.
# Default deps assume distro -dev packages or a deps prefix with:
#   opus lame vpx openh264 svtav1 dav1d kvazaar ass webp zlib
# kvazaar (BSD-3) is the H.265 software fallback, on by default since
# J3; distro libkvazaar-dev or build-deps-pinned.sh prefix provides it.
# Override with --deps "..." (empty string = native-only build).
set -euo pipefail
source "$(dirname "$0")/common.sh"
tc_parse_args "$@"
: "${TC_DEPS:=opus lame vpx openh264 svtav1 dav1d kvazaar ass webp zlib}"

flags=(--target-os=linux)
# VAAPI: only when libva is actually available, else configure fails
# on machines without it; the encoder matrix records the absence.
if [[ "${TC_LINUX_VAAPI:-auto}" == "1" ]] || \
   { [[ "${TC_LINUX_VAAPI:-auto}" == "auto" ]] && \
     pkg-config --exists libva 2>/dev/null; }; then
  flags+=(--enable-vaapi --enable-libdrm
          --enable-encoder=h264_vaapi,hevc_vaapi,vp9_vaapi,av1_vaapi
          --enable-hwaccel=h264_vaapi,hevc_vaapi,vp9_vaapi,av1_vaapi)
else
  echo "note: libva not found, building without VAAPI (set TC_LINUX_VAAPI=1 to force)"
fi
if [[ "${TC_LINUX_V4L2:-0}" == "1" ]]; then
  flags+=(--enable-v4l2-m2m
          --enable-encoder=h264_v4l2m2m,hevc_v4l2m2m)
fi
if [[ "${TC_LINUX_NVENC:-0}" == "1" ]]; then
  flags+=(--enable-ffnvcodec --enable-nvenc --enable-encoder=h264_nvenc,hevc_nvenc,av1_nvenc)
fi
if [[ "${TC_LINUX_QSV:-0}" == "1" ]]; then
  flags+=(--enable-libvpl --enable-encoder=h264_qsv,hevc_qsv,vp9_qsv,av1_qsv)
fi
tc_configure_and_build "linux-$(uname -m)" "${flags[@]}"
