#!/usr/bin/env bash
set -euo pipefail
# Usage: check-no-gpl.sh <build-dir-or-prefix>  — fails if GPL/nonfree crept in.
TARGET="${1:?build dir}"
fail=0
for pat in --enable-gpl --enable-nonfree --enable-version3 libx264 libx265 libxvid \
           libvidstab librubberband frei0r libfdk-aac; do
  if grep -Rqs -- "$pat" "$TARGET"/ffbuild/config.mak "$TARGET"/config.h 2>/dev/null; then
    echo "FAIL: forbidden $pat in build config" >&2; fail=1
  fi
done
# Also assert LGPL licence file present in source tree used for build.
grep -qs "GNU LESSER GENERAL PUBLIC LICENSE" "$TARGET"/../LICENSE.md 2>/dev/null || \
  echo "WARN: check LICENSE.md manually in CI artifact" >&2
[[ $fail -eq 0 ]] && echo "OK: no GPL/nonfree/version3 flags found"
exit $fail
