#!/usr/bin/env bash
# Windows LGPL-clean FFmpeg build (I3), run under MSYS2 bash with the
# MSVC toolchain (--toolchain=msvc) so DLLs match the Flutter Windows
# runner. HW encode: MediaFoundation + D3D11VA; NVENC/QSV/AMF opt-in
# via TC_WIN_NVENC=1 / TC_WIN_QSV=1 / TC_WIN_AMF=1 (MIT headers in
# TC_DEPS_PREFIX). Deps built with MSVC (vcpkg pinned baseline) into
# TC_DEPS_PREFIX; default TC_DEPS empty (native + MF) until then.
# DLLs ship beside the exe (LGPL relinkable), Authenticode-signed.
# NOT RUN on Linux prep host; windows CI runner is the proof.
set -euo pipefail
source "$(dirname "$0")/common.sh"
export TC_EXPECT_CONFIG="CONFIG_H264_MF_ENCODER CONFIG_HEVC_MF_ENCODER"
tc_parse_args "$@"
: "${TC_DEPS:=}"
flags=(--target-os=win64 --arch=x86_64 --toolchain=msvc
       --enable-mediafoundation --enable-d3d11va
       --enable-encoder=h264_mf,hevc_mf,av1_mf)
[[ "${TC_WIN_NVENC:-0}" == "1" ]] && \
  flags+=(--enable-nvenc --enable-encoder=h264_nvenc,hevc_nvenc,av1_nvenc)
[[ "${TC_WIN_QSV:-0}" == "1" ]] && \
  flags+=(--enable-libvpl --enable-encoder=h264_qsv,hevc_qsv,vp9_qsv,av1_qsv)
[[ "${TC_WIN_AMF:-0}" == "1" ]] && \
  flags+=(--enable-amf --enable-encoder=h264_amf,hevc_amf,av1_amf)
tc_configure_and_build "windows-x64" "${flags[@]}"
