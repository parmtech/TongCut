#!/usr/bin/env bash
set -euo pipefail
# Dev/CI probe (desktop ffmpeg CLI only; in-app probe is native code, see ENCODER_PROBE.md).
# Listing an encoder != it works: trial-encode 10 frames for each candidate.
FFMPEG="${FFMPEG:-ffmpeg}"
ENC_LIST="$("$FFMPEG" -hide_banner -encoders 2>/dev/null)"
grep -E '264|265|hevc|aac|vp9|av1' <<<"$ENC_LIST" || true
for enc in h264_videotoolbox hevc_videotoolbox h264_mediacodec hevc_mediacodec \
           h264_mf hevc_mf h264_nvenc hevc_nvenc h264_qsv hevc_qsv \
           h264_vaapi hevc_vaapi h264_amf hevc_amf libopenh264 libkvazaar; do
  if grep -qw "$enc" <<<"$ENC_LIST"; then  # no pipe: pipefail+grep -q = SIGPIPE false-ABSENT
    if timeout 15 "$FFMPEG" -hide_banner -loglevel error -y -f lavfi \
        -i testsrc2=size=640x360:rate=30:duration=0.34 -frames:v 10 \
        -c:v "$enc" -f null - 2>/tmp/probe-$enc.log; then
      echo "PASS trial-encode $enc"
    else echo "FAIL trial-encode $enc (see /tmp/probe-$enc.log)"; fi
  else echo "ABSENT $enc"; fi
done
