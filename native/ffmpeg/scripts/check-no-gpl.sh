#!/usr/bin/env bash
# Licence gate (I3): fail if a configured/built FFmpeg contains any
# GPL / nonfree / version3 component, or lacks the LGPL guardrails.
# Usage:
#   check-no-gpl.sh <build-dir>          (dir with ffbuild/config.mak)
#   check-no-gpl.sh --buildconf <file>   (saved `ffmpeg -buildconf`)
# Exit 0 = LGPL-clean, 1 = forbidden component, 2 = cannot verify
# (fail closed: unverifiable is not clean).
set -euo pipefail

FORBIDDEN=(
  --enable-gpl --enable-nonfree --enable-version3
  libx264 libx265 libxvid libfdk-aac libvidstab librubberband
  frei0r libdvdread libdvdnav libcdio libopencore-amrwb
  libvo-amrwbenc libtls openssl
)
# Note: libgnutls/libnettle force version3 in some configurations and
# TongCut disables network anyway; flag them if they appear enabled.
FORBIDDEN+=(--enable-libgnutls --enable-libnettle)

check_text() { # $1 = file with configure line / config
  local file="$1" fail=0 pat
  for pat in "${FORBIDDEN[@]}"; do
    if grep -qs -- "$pat" "$file"; then
      echo "FAIL: forbidden '$pat' in $file" >&2; fail=1
    fi
  done
  # Guardrails must be positively present, not merely absent-forbidden.
  for pat in --disable-gpl --disable-nonfree --disable-version3; do
    if ! grep -qs -- "$pat" "$file"; then
      echo "FAIL: guardrail '$pat' missing in $file" >&2; fail=1
    fi
  done
  return $fail
}

if [[ "${1:-}" == "--buildconf" ]]; then
  [[ -f "${2:-}" ]] || { echo "FAIL: no buildconf file" >&2; exit 2; }
  if check_text "$2"; then echo "OK: LGPL-clean (buildconf)"; exit 0;
  else exit 1; fi
fi

TARGET="${1:?build dir}"
CONFIG_MAK="$TARGET/ffbuild/config.mak"
[[ -f "$CONFIG_MAK" ]] || {
  echo "FAIL: $CONFIG_MAK not found -- cannot verify licence, refusing" >&2
  exit 2
}
# The full configure line is recorded in config.mak (FFMPEG_CONFIGURATION)
# and config.h; check both, plus enabled-component defines.
fail=0
check_text "$CONFIG_MAK" || fail=1
if [[ -f "$TARGET/config.h" ]]; then
  for pat in CONFIG_LIBX264 CONFIG_LIBX265 CONFIG_LIBXVID \
             CONFIG_LIBFDK_AAC CONFIG_GPL CONFIG_NONFREE CONFIG_VERSION3; do
    if grep -qs "^#define $pat 1" "$TARGET/config.h"; then
      echo "FAIL: $pat enabled in config.h" >&2; fail=1
    fi
  done
fi
if [[ $fail -eq 0 ]]; then
  echo "OK: no GPL/nonfree/version3 components; LGPL guardrails present"
fi
exit $fail
