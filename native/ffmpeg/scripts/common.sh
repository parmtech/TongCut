#!/usr/bin/env bash
# Shared LGPL-only FFmpeg configure logic for TongCut (I3).
#
# Sourced by the per-platform build-*.sh scripts. Design rules:
#   * --disable-gpl --disable-nonfree --disable-version3 ALWAYS.
#     FFmpeg stays LGPL-2.1-or-later. No libx264/libx265/libxvid/
#     libfdk-aac/libvidstab/librubberband/frei0r, ever -- enabling any
#     of them is a licence-decision change, not a build tweak.
#   * --disable-autodetect + --disable-everything + explicit allowlists,
#     so a stray GPL library on a build machine can never sneak into
#     the artifact and the build is reproducible.
#   * External deps are opt-in by name (TC_DEPS) and each name maps to
#     LGPL/BSD/MIT/ISC components only. Unknown or forbidden dep names
#     fail closed before configure runs.
#   * Shared libraries only (--enable-shared --disable-static) so the
#     LGPL relink/replace obligation can be honoured on every platform.
#
# Environment interface (all platform scripts):
#   TC_SRC        FFmpeg source dir (default: <repo>/third_party/ffmpeg-<ver>)
#   TC_PREFIX     install prefix    (default: <repo>/third_party/prefix/<platform>)
#   TC_DEPS_PREFIX prefix where external deps were built (pkg-config)
#   TC_BUILD_DIR  out-of-tree build dir
#   TC_DEPS       space list: opus lame vpx openh264 svtav1 aom dav1d kvazaar
#                 ass webp zlib   (default set per platform script)
#   TC_JOBS       parallel make jobs (default: nproc / 4)
#   TC_DRY_RUN=1  print the exact configure command and exit 0
#   TC_WITH_PROGRAMS=1  also build ffmpeg/ffprobe CLI (CI proof only;
#                 shipped app links libraries, --disable-programs)
set -euo pipefail

TC_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TC_FFMPEG_DIR="$(cd "$TC_SCRIPT_DIR/.." && pwd)"
TC_REPO_ROOT="$(cd "$TC_FFMPEG_DIR/../.." && pwd)"

# shellcheck disable=SC1091
source "$TC_FFMPEG_DIR/VERSION_PIN.txt"

tc_die() { echo "ERROR: $*" >&2; exit 1; }

tc_parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dry-run) TC_DRY_RUN=1 ;;
      --with-programs) TC_WITH_PROGRAMS=1 ;;
      --src) TC_SRC="$2"; shift ;;
      --prefix) TC_PREFIX="$2"; shift ;;
      --deps-prefix) TC_DEPS_PREFIX="$2"; shift ;;
      --build-dir) TC_BUILD_DIR="$2"; shift ;;
      --deps) TC_DEPS="$2"; shift ;;
      *) tc_die "unknown argument: $1 (see header of scripts/common.sh)" ;;
    esac
    shift
  done
}

# Map TC_DEPS names -> configure flags. Fail closed on anything else.
tc_dep_flags() {
  TC_DEP_FLAGS=()
  local dep
  for dep in ${TC_DEPS:-}; do
    case "$dep" in
      opus)     TC_DEP_FLAGS+=(--enable-libopus --enable-encoder=libopus) ;;
      lame)     TC_DEP_FLAGS+=(--enable-libmp3lame --enable-encoder=libmp3lame) ;;
      # NOTE: configure component names use underscores (libvpx_vp9);
      # the CLI encoder name is libvpx-vp9. Wrong names are silently
      # ignored by configure -- tc_assert_components catches that.
      vpx)      TC_DEP_FLAGS+=(--enable-libvpx --enable-encoder=libvpx_vp9
                               --enable-decoder=libvpx_vp9) ;;
      openh264) TC_DEP_FLAGS+=(--enable-libopenh264 --enable-encoder=libopenh264) ;;
      svtav1)   TC_DEP_FLAGS+=(--enable-libsvtav1 --enable-encoder=libsvtav1) ;;
      aom)      TC_DEP_FLAGS+=(--enable-libaom --enable-encoder=libaom_av1) ;;
      kvazaar)  TC_DEP_FLAGS+=(--enable-libkvazaar --enable-encoder=libkvazaar) ;;
      # Native av1 decoder is hwaccel-only; dav1d (BSD-2) is the
      # software AV1 decoder. Without it AV1 files cannot be decoded.
      dav1d)    TC_DEP_FLAGS+=(--enable-libdav1d --enable-decoder=libdav1d) ;;
      ass)      TC_DEP_FLAGS+=(--enable-libass --enable-libfreetype
                               --enable-libfribidi --enable-libharfbuzz
                               --enable-filter=subtitles,ass,drawtext) ;;
      webp)     TC_DEP_FLAGS+=(--enable-libwebp --enable-encoder=libwebp
                               --enable-decoder=libwebp) ;;
      zlib)     TC_DEP_FLAGS+=(--enable-zlib) ;;
      x264|x265|xvid|fdk-aac|vidstab|rubberband|frei0r|openssl|gnutls)
        tc_die "dep '$dep' is GPL/nonfree/version3 and forbidden in the LGPL-clean build" ;;
      *) tc_die "unknown dep '$dep' (allowed: opus lame vpx openh264 svtav1 aom dav1d kvazaar ass webp zlib)" ;;
    esac
  done
}

tc_common_flags() {
  TC_COMMON_FLAGS=(
    # --- licence guardrails (never remove) ---
    --disable-gpl --disable-nonfree --disable-version3
    --disable-autodetect
    # --- shape: shared libs, no network, no devices ---
    --enable-shared --disable-static
    --disable-doc --disable-debug
    --disable-network --disable-avdevice
    --enable-pic --enable-pthreads
    --disable-everything
    # local files only
    --enable-protocol=file,pipe,data
    # containers (mov demuxer covers mp4/m4a/mov; matroska covers webm)
    --enable-demuxer=mov,matroska,mp3,wav,flac,ogg,image2,image2pipe,gif,avi,mpegts,aac,concat,srt,ass
    --enable-muxer=mp4,mov,matroska,webm,mp3,wav,flac,ogg,image2,gif,null,srt,ass,webvtt
    --enable-parser=h264,hevc,vp9,av1,aac,mpegaudio,opus,vorbis,flac,png,mjpeg
    --enable-bsf=aac_adtstoasc,h264_mp4toannexb,hevc_mp4toannexb,extract_extradata,vp9_superframe,av1_frame_merge
    # native LGPL decoders
    --enable-decoder=h264,hevc,vp9,av1,mpeg4,mjpeg,png,webp,gif,bmp,aac,mp3,opus,vorbis,flac,alac,pcm_s16le,pcm_s24le,pcm_f32le,pcm_s16be,srt,ass,movtext,webvtt
    # native LGPL encoders (software H.264/H.265/VP9/AV1 come from the
    # opt-in BSD deps above; hardware encoders from platform scripts)
    --enable-encoder=aac,flac,alac,pcm_s16le,png,mjpeg,gif,srt,ass,movtext,webvtt
    # Filters used by the timeline/render IR (expand only with tests).
    # NOTE: eq, boxblur and hqdn3d are GPL filters in FFmpeg and are
    # therefore absent from this build -- use colorbalance/curves/lut3d
    # (eq), gblur (boxblur), nlmeans (hqdn3d). Render code must not
    # emit the GPL filter names (J1: colour/blur/denoise compile to
    # colorbalance+curves+hue / gblur / nlmeans).
    # J1 compositing additions (all LGPL, covered by the app
    # compositing integration test): asetpts/adelay/apad (audio mix
    # timing), color/anullsrc (gap + background segments),
    # colorchannelmixer (overlay/transform opacity).
    # Canvas-depth addition: drawbox (LGPL) draws the frame border
    # in the shared preview/export graph; covered by the canvas
    # pixel tests. (hstack/vstack are NOT enabled: test fixtures
    # must not use them against the pinned build.)
    # Timeline-completeness addition: loop (native LGPL) holds a
    # freeze frame; reverse/areverse were already enabled and are
    # now asserted below with it.
    # N5a export additions: nullsink/anullsink sink the unused
    # stream in GIF (no audio) and audio-only (no video) exports —
    # an unconnected filtergraph output is an FFmpeg error. Covered
    # by the synthetic per-format export test.
    # Layer-animation/effect-library addition (all core LGPL):
    # geq (mask alpha + strength-envelope mask), maskedmerge
    # (effect strength envelope), deshake (stabilize),
    # acrossfade (transition audio) — already emitted by the
    # planner — plus the effect-library filters rgbashift,
    # noise, pixelize, edgedetect, lutrgb, pseudocolor,
    # lagfun, tmix, scroll. Slice E addition: tpad (LGPL) pads
    # overlay/sticker secondaries with transparent frames from
    # t=0 so framesync never queues the main stream waiting for
    # a late layer (complex-timeline hang); the blend path
    # already emitted tpad before it was allowlisted. Covered
    # by the layer-animation /
    # effect-library real-FFmpeg pixel tests. NOTE: negate is a
    # GPL filter (silently dropped by --disable-gpl); invert
    # compiles to lutrgb negval instead.
    --enable-filter=scale,crop,pad,rotate,transpose,hflip,vflip,fps,format,setsar,settb,setpts,asetpts,trim,atrim,concat,split,asplit,overlay,blend,xfade,acrossfade,fade,hue,curves,lut3d,lutrgb,colorbalance,colorchannelmixer,chromakey,gblur,unsharp,vignette,zoompan,tblend,volume,amix,amerge,afade,adelay,apad,aresample,aformat,anull,null,color,anullsrc,alimiter,dynaudnorm,loudnorm,sidechaincompress,pan,channelmap,atempo,areverse,reverse,loop,framerate,minterpolate,deflicker,nlmeans,palettegen,paletteuse,nullsink,anullsink,drawbox,geq,maskedmerge,deshake,rgbashift,noise,pixelize,edgedetect,pseudocolor,lagfun,tmix,scroll,tpad
    --enable-swscale --enable-swresample --enable-avfilter
    --enable-avcodec --enable-avformat --enable-avutil
  )
  if [[ "${TC_WITH_PROGRAMS:-0}" == "1" ]]; then
    # lavfi indev needs avdevice; shipped builds keep it disabled.
    TC_COMMON_FLAGS+=(--enable-ffmpeg --enable-ffprobe --enable-avdevice
                      --enable-indev=lavfi --enable-demuxer=lavfi
                      --enable-filter=testsrc2,sine,aevalsrc
                      --enable-decoder=wrapped_avframe --enable-encoder=wrapped_avframe)
  else
    TC_COMMON_FLAGS+=(--disable-programs)
  fi
}

# configure silently ignores unknown component names, so verify the
# components we asked for actually got enabled. TC_EXPECT_CONFIG may
# list extra CONFIG_* names (platform HW encoders).
tc_assert_components() {
  local build="$1" cfg fail=0
  local -a expect=(CONFIG_SCALE_FILTER CONFIG_CROP_FILTER CONFIG_XFADE_FILTER CONFIG_OVERLAY_FILTER
                   CONFIG_GEQ_FILTER CONFIG_MASKEDMERGE_FILTER CONFIG_DESHAKE_FILTER
                   CONFIG_RGBASHIFT_FILTER CONFIG_NOISE_FILTER CONFIG_PIXELIZE_FILTER
                   CONFIG_EDGEDETECT_FILTER CONFIG_LUTRGB_FILTER
                   CONFIG_PSEUDOCOLOR_FILTER CONFIG_LAGFUN_FILTER CONFIG_TMIX_FILTER
                   CONFIG_SCROLL_FILTER CONFIG_ACROSSFADE_FILTER
                   CONFIG_COLORBALANCE_FILTER CONFIG_GBLUR_FILTER CONFIG_NLMEANS_FILTER
                   CONFIG_AMIX_FILTER CONFIG_ADELAY_FILTER CONFIG_APAD_FILTER
                   CONFIG_ASETPTS_FILTER CONFIG_COLOR_FILTER CONFIG_ANULLSRC_FILTER
                   CONFIG_COLORCHANNELMIXER_FILTER CONFIG_DRAWBOX_FILTER
                   CONFIG_REVERSE_FILTER CONFIG_AREVERSE_FILTER CONFIG_LOOP_FILTER
                   CONFIG_TPAD_FILTER
                   CONFIG_MJPEG_ENCODER)
  # png encoder selects zlib: configure silently drops it when
  # zlib is absent (exact Android emulator evidence 2027-01-01:
  # drawtext frame PNG 'Encoder not found'). Assert it whenever
  # zlib is in the dep set; native-only builds without zlib
  # (apple-lgpl-build) legitimately lack it.
  case " ${TC_DEPS:-} " in
    *" zlib "*) expect+=(CONFIG_PNG_ENCODER) ;;
  esac
  local dep
  for dep in ${TC_DEPS:-}; do
    case "$dep" in
      opus) expect+=(CONFIG_LIBOPUS_ENCODER) ;;
      lame) expect+=(CONFIG_LIBMP3LAME_ENCODER) ;;
      vpx) expect+=(CONFIG_LIBVPX_VP9_ENCODER) ;;
      openh264) expect+=(CONFIG_LIBOPENH264_ENCODER) ;;
      svtav1) expect+=(CONFIG_LIBSVTAV1_ENCODER) ;;
      aom) expect+=(CONFIG_LIBAOM_AV1_ENCODER) ;;
      kvazaar) expect+=(CONFIG_LIBKVAZAAR_ENCODER) ;;
      dav1d) expect+=(CONFIG_LIBDAV1D_DECODER) ;;
      ass) expect+=(CONFIG_LIBASS CONFIG_LIBFREETYPE CONFIG_LIBFRIBIDI CONFIG_LIBHARFBUZZ CONFIG_DRAWTEXT_FILTER CONFIG_SUBTITLES_FILTER CONFIG_ASS_FILTER) ;;
      webp) expect+=(CONFIG_LIBWEBP_ENCODER) ;;
    esac
  done
  for cfg in ${TC_EXPECT_CONFIG:-}; do expect+=("$cfg"); done
  for cfg in ${expect[@]+"${expect[@]}"}; do
    if ! grep -qs "^$cfg=yes" "$build/ffbuild/config.mak"; then
      echo "FAIL: expected component $cfg not enabled after configure" >&2
      fail=1
    fi
  done
  [[ $fail -eq 0 ]] || tc_die "configure did not enable requested components (see above)"
  echo "OK: requested components enabled (${expect[*]:-none})"
}

# tc_configure_and_build <platform-label> <platform-flags...>
tc_configure_and_build() {
  local platform="$1"; shift
  local src="${TC_SRC:-$TC_REPO_ROOT/third_party/ffmpeg-$FFMPEG_VERSION}"
  local prefix="${TC_PREFIX:-$TC_REPO_ROOT/third_party/prefix/$platform}"
  local build="${TC_BUILD_DIR:-$TC_REPO_ROOT/third_party/build/$platform}"
  local jobs="${TC_JOBS:-$(nproc 2>/dev/null || echo 4)}"

  tc_dep_flags
  tc_common_flags
  local -a cmd=("$src/configure"
    "${TC_COMMON_FLAGS[@]}" ${TC_DEP_FLAGS[@]+"${TC_DEP_FLAGS[@]}"} "$@"
    --prefix="$prefix")
  # Escape hatch for deps-prefix include/lib paths (e.g. distro -dev
  # packages extracted to a prefix, or vcpkg on Windows).
  [[ -n "${TC_EXTRA_CFLAGS:-}" ]] && cmd+=(--extra-cflags="$TC_EXTRA_CFLAGS")
  [[ -n "${TC_EXTRA_LDFLAGS:-}" ]] && cmd+=(--extra-ldflags="$TC_EXTRA_LDFLAGS")

  if [[ "${TC_DRY_RUN:-0}" == "1" ]]; then
    printf 'DRY-RUN %s configure:' "$platform"
    printf ' %q' "${cmd[@]}"
    printf '\n'
    return 0
  fi

  [[ -x "$src/configure" ]] || tc_die \
    "FFmpeg source not found at $src -- run scripts/fetch-verify.sh first"
  if [[ -n "${TC_DEPS_PREFIX:-}" ]]; then
    export PKG_CONFIG_PATH="$TC_DEPS_PREFIX/lib/pkgconfig:$TC_DEPS_PREFIX/lib64/pkgconfig:${PKG_CONFIG_PATH:-}"
  fi
  mkdir -p "$build" "$prefix"
  echo "== TongCut FFmpeg $FFMPEG_VERSION ($platform) LGPL-clean build =="
  echo "src=$src prefix=$prefix build=$build deps='${TC_DEPS:-}'"
  (cd "$build" && "${cmd[@]}")
  # Licence gate + component assertion on the actual configured
  # build, before compiling.
  "$TC_SCRIPT_DIR/check-no-gpl.sh" "$build"
  tc_assert_components "$build"
  # Parallel-build generated-file race (FFmpeg 9.1, PR #161
  # analyze-test shard 24: "cc1: fatal error:
  # libswscale/x86/uops_macros.gen.asm: No such file or
  # directory" while sibling shards built the same tree
  # clean). Pre-generate that file serially where the target
  # exists (x86 only; a no-op failure elsewhere), then retry
  # the parallel make once: the retry reuses completed
  # objects and fails again on any genuine compile error, so
  # it cannot mask a real failure -- it only lets a
  # generated file that lost the race exist on the rerun.
  make -C "$build" libswscale/x86/uops_macros.gen.asm \
    >/dev/null 2>&1 || true
  make -C "$build" -j"$jobs" || {
    echo "notice: parallel make failed; retrying once" \
      "(generated-file race guard, see common.sh)"
    make -C "$build" -j"$jobs"
  }
  make -C "$build" install
  # Record exactly what was built, for notices/SBOM/reproducibility.
  {
    echo "platform=$platform"
    echo "ffmpeg_version=$FFMPEG_VERSION"
    echo "ffmpeg_sha256=$FFMPEG_SHA256"
    echo "deps=${TC_DEPS:-}"
    printf 'configure='
    printf '%q ' "${cmd[@]}"
    echo
  } > "$prefix/tongcut-ffmpeg-build-info.txt"
  echo "OK $platform -> $prefix (build-info recorded)"
}
