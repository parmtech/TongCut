#!/usr/bin/env bash
# Shared LGPL-only configure flags. Sourced by platform scripts. NOT RUN in prep env.
set -euo pipefail
# --- Licence guardrails: no GPL, no nonfree, no version3 (stay LGPL-2.1-or-later) ---
# Any dependency that forces --enable-gpl/--enable-version3/--enable-nonfree is a
# STOP: drop the dependency or get an explicit owner licence decision. Never add:
#   libx264 libx265 libxvid libvidstab librubberband frei0r libdvdread libdvdnav
#   libfdk-aac(nonfree) openssl(nonfree with FFmpeg) libopencore-*(version3)
COMMON_FLAGS=(
  --disable-gpl --disable-nonfree --disable-version3
  --enable-shared --disable-static
  --disable-programs --disable-doc --disable-debug
  --disable-network --disable-avdevice
  --enable-pic --enable-pthreads
  --disable-everything
  # containers / protocols (local files only; no network attack surface)
  --enable-protocol=file,pipe,data
  --enable-demuxer=mov,matroska,webm,mp3,wav,flac,ogg,image2,image2pipe,gif,mp4,m4a,avi,mpegts,aac,mp3
  --enable-muxer=mp4,mov,matroska,webm,mp3,wav,flac,ogg,image2,gif,null,mp4
  --enable-parser=h264,hevc,vp9,av1,aac,mpegaudio,opus,vorbis,flac,png,mjpeg
  --enable-bsf=aac_adtstoasc,h264_mp4toannexb,hevc_mp4toannexb,extract_extradata,vp9_superframe,av1_frame_merge
  # decoders (native, LGPL)
  --enable-decoder=h264,hevc,vp9,av1,mpeg4,mjpeg,png,webp,gif,bmp,aac,mp3,opus,vorbis,flac,alac,pcm_s16le,pcm_s24le,pcm_f32le,pcm_s16be
  # software encoders (LGPL/BSD only — NO libx264/libx265)
  --enable-encoder=aac,libopus,libmp3lame,flac,alac,pcm_s16le,png,mjpeg,libvpx-vp9,libopenh264
  # libkvazaar (HEVC, BSD-3) optional: enable only after CI licence+quality check
  # external libs (all LGPL/BSD/MIT/ISC; each needs its own pin+checksum in CI)
  --enable-libopus --enable-libmp3lame --enable-libvpx --enable-libopenh264
  --enable-libass --enable-libfreetype --enable-libfribidi --enable-libharfbuzz
  --enable-libwebp --enable-zlib
  # filters used by timeline IR (see FILTERGRAPH_PARITY.md; expand only with tests)
  --enable-filter=scale,crop,pad,rotate,transpose,hflip,vflip,fps,format,setsar,settb,setpts,trim,atrim,concat,split,asplit,overlay,blend,xfade,fade,eq,hue,curves,lut3d,colorbalance,chromakey,gblur,boxblur,unsharp,vignette,zoompan,tblend,subtitles,ass,volume,amix,amerge,afade,aresample,aformat,anull,null,alimiter,dynaudnorm,loudnorm,sidechaincompress,pan,channelmap,atempo,areverse,reverse,framerate,minterpolate,deflicker,hqdn3d,nlmeans
  --enable-swscale --enable-swresample --enable-avfilter --enable-avcodec --enable-avformat --enable-avutil
)
# Platform scripts append HW encoders/decoders + toolchain flags, then run:
#   "$SRC/configure" "${COMMON_FLAGS[@]}" "${PLATFORM_FLAGS[@]}" --prefix="$PREFIX"
# Post-build MUST run scripts/check-no-gpl.sh on the built libs / config.
