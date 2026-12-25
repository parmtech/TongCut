#!/usr/bin/env bash
# Desktop/CI encoder probe (I3): trial-encode 10 synthetic frames with
# every LGPL-clean candidate for this platform. Listing != working.
# In-app probing is native code (see ENCODER_PROBE.md); this is the
# CI analogue and must agree with packages/tongcut_export's matrix.
# Usage: FFMPEG=/path/to/ffmpeg probe-encoders.sh [linux|macos|windows|android|ios]
# Output: one "PASS|FAIL|ABSENT <encoder>" line per candidate, plus a
# tally. Exit 0 always (absence is data); --require a,b makes missing
# trial-passes for those encoders exit 1.
set -uo pipefail
FFMPEG="${FFMPEG:-ffmpeg}"
PLATFORM="${1:-linux}"
REQUIRE=""
[[ "${2:-}" == "--require" ]] && REQUIRE="${3:-}"

case "$PLATFORM" in
  linux)   CANDIDATES="h264_nvenc hevc_nvenc av1_nvenc h264_qsv hevc_qsv vp9_qsv av1_qsv h264_vaapi hevc_vaapi vp9_vaapi av1_vaapi h264_v4l2m2m hevc_v4l2m2m libopenh264 libkvazaar libvpx-vp9 libsvtav1 libaom-av1" ;;
  macos|ios) CANDIDATES="h264_videotoolbox hevc_videotoolbox libopenh264 libkvazaar libvpx-vp9 libsvtav1 libaom-av1" ;;
  windows) CANDIDATES="h264_mf hevc_mf av1_mf h264_nvenc hevc_nvenc av1_nvenc h264_qsv hevc_qsv vp9_qsv av1_qsv h264_amf hevc_amf av1_amf libopenh264 libkvazaar libvpx-vp9 libsvtav1 libaom-av1" ;;
  android) CANDIDATES="h264_mediacodec hevc_mediacodec vp9_mediacodec av1_mediacodec libopenh264 libkvazaar libvpx-vp9 libsvtav1 libaom-av1" ;;
  *) echo "unknown platform: $PLATFORM" >&2; exit 2 ;;
esac

command -v timeout >/dev/null || TIMEOUT="env"
ENC_LIST="$("$FFMPEG" -hide_banner -encoders 2>/dev/null)" || {
  echo "FAIL: cannot run $FFMPEG -encoders" >&2; exit 2; }
# GPL/nonfree presence means this is not a TongCut LGPL build.
for bad in libx264 libx265 libxvid libfdk_aac; do
  if awk '{print $2}' <<<"$ENC_LIST" | grep -qx "$bad"; then
    echo "WARNING: $bad present -- NOT an LGPL-clean TongCut build (never selected)"
  fi
done

pass=0; fail=0; absent=0; missing_required=""
for enc in $CANDIDATES; do
  if ! awk '{print $2}' <<<"$ENC_LIST" | grep -qx "$enc"; then
    echo "ABSENT $enc"; absent=$((absent+1))
    case ",$REQUIRE," in *",$enc,"*) missing_required="$missing_required $enc";; esac
    continue
  fi
  extra=(); vf=()
  if [[ "$enc" == *_vaapi ]]; then
    extra=(-init_hw_device vaapi=va:/dev/dri/renderD128 -filter_hw_device va)
    vf=(-vf format=nv12,hwupload)
  fi
  if ${TIMEOUT:-timeout 30} "$FFMPEG" -hide_banner -loglevel error -y ${extra[@]+"${extra[@]}"} \
      -f lavfi -i testsrc2=size=640x360:rate=30:duration=0.34 \
      -frames:v 10 ${vf[@]+"${vf[@]}"} -c:v "$enc" -f null - \
      2>"/tmp/tongcut-probe-$enc.log"; then
    echo "PASS trial-encode $enc"; pass=$((pass+1))
  else
    echo "FAIL trial-encode $enc (see /tmp/tongcut-probe-$enc.log)"
    fail=$((fail+1))
    case ",$REQUIRE," in *",$enc,"*) missing_required="$missing_required $enc";; esac
  fi
done
echo "probe tally ($PLATFORM): pass=$pass fail=$fail absent=$absent"
if [[ -n "$missing_required" ]]; then
  echo "FAIL: required encoders not trial-passed:$missing_required" >&2
  exit 1
fi
exit 0
