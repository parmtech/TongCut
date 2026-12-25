#!/usr/bin/env bash
set -euo pipefail
# Fetch pinned tarball, verify PGP signature AND recorded SHA-256. Fail closed.
source "$(dirname "$0")/../VERSION_PIN.txt" 2>/dev/null || { echo "pin file not shell-sourceable as-is; parse in CI"; }
# NOTE: VERSION_PIN.txt is KEY=VALUE with comments — sourceable by bash. Verify:
: "${FFMPEG_VERSION:?}" "${FFMPEG_SHA256:?}"
if [[ "$FFMPEG_SHA256" == REPLACE_* ]]; then
  echo "FATAL: FFMPEG_SHA256 placeholder — fill from PGP-verified official tarball first" >&2; exit 1
fi
mkdir -p third_party && cd third_party
curl -fLO "$FFMPEG_URL" && curl -fLO "$FFMPEG_SIG_URL"
curl -fsSL https://ffmpeg.org/ffmpeg-devel.asc | gpg --import
gpg --verify "${FFMPEG_TARBALL}.asc" "$FFMPEG_TARBALL"
echo "${FFMPEG_SHA256}  ${FFMPEG_TARBALL}" | sha256sum -c -
tar -xf "$FFMPEG_TARBALL"
echo "OK ffmpeg-$FFMPEG_VERSION verified (PGP + SHA256)"
# Same pattern required for EVERY external dep (opus, lame, vpx, openh264, ass,
# freetype, fribidi, harfbuzz, webp, kvazaar if used): pin version+URL+SHA256 in
# third_party/PINS.txt (to be created in CI), verify before build, no floating.
