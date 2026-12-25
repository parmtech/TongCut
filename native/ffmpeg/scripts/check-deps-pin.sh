#!/usr/bin/env bash
# Validate DEPS_PIN.txt (J3): every required dep pinned with version,
# licence, https URL and 64-hex SHA-256; no TODO rows; no forbidden
# GPL/nonfree dep pinned. Fail closed. Usage: check-deps-pin.sh [file]
set -euo pipefail
FILE="${1:-$(cd "$(dirname "$0")/.." && pwd)/DEPS_PIN.txt}"
[[ -f "$FILE" ]] || { echo "FAIL: $FILE not found" >&2; exit 2; }
REQUIRED="opus lame vpx openh264 svtav1 aom dav1d kvazaar ass freetype fribidi harfbuzz webp zlib nv-codec-headers libvpl amf-headers"
FORBIDDEN="x264 x265 xvid fdk-aac vidstab rubberband frei0r dvdread dvdnav cdio opencore vo-amrwbenc openssl gnutls"
fail=0; seen=""
while IFS='|' read -r name version licence url sha extra; do
  sha="${sha%$'\r'}"; extra="${extra%$'\r'}"
  case "$name" in ''|'#'*) continue;; esac
  seen="$seen $name"
  if [[ -n "${extra:-}" || -z "${version:-}" || -z "${licence:-}" \
        || "$url" != https://* || ! "$sha" =~ ^[0-9a-f]{64}$ ]]; then
    echo "FAIL: malformed pin row: $name" >&2; fail=1
  fi
  case " $FORBIDDEN " in *" $name "*) echo "FAIL: forbidden dep pinned: $name" >&2; fail=1;; esac
done < "$FILE"
for r in $REQUIRED; do
  case " $seen " in *" $r "*) ;; *) echo "FAIL: required dep not pinned: $r" >&2; fail=1;; esac
done
if grep -v '^#' "$FILE" | grep -q 'TODO'; then echo "FAIL: TODO row remains in $FILE" >&2; fail=1; fi
[[ $fail -eq 0 ]] && echo "OK: DEPS_PIN complete ($(echo $seen | wc -w) deps pinned, no TODO, none forbidden)"
exit $fail
