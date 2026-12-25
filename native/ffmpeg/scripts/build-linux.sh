#!/usr/bin/env bash
set -euo pipefail
# Linux: x86_64 + aarch64 shared libs, VAAPI (+NVENC/QSV if headers available in CI image).
# NOT RUN as LGPL build in prep (only system GPL ffmpeg smoke). CI: pinned container
# (glibc baseline e.g. Ubuntu 22.04) for AppImage/Flatpak/deb compatibility.
# Flags: --enable-vaapi --enable-encoder=h264_vaapi,hevc_vaapi
#        --enable-libdrm ; NVENC needs nv-codec-headers (MIT) --enable-nvenc
#        QSV needs libvpl (MIT) --enable-libvpl --enable-encoder=h264_qsv,hevc_qsv
echo "TODO CI: implement per BUILD_PLAN.md §Linux"; exit 2
