#!/usr/bin/env bash
# Fetch the pinned FFmpeg tarball and verify PGP signature (against the
# pinned release-key fingerprint) AND the recorded SHA-256. Fail closed
# on any mismatch. Extracts to <repo>/third_party/ffmpeg-<version>.
# Usage: fetch-verify.sh [dest-dir]   (default <repo>/third_party)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/../VERSION_PIN.txt"
DEST="${1:-$SCRIPT_DIR/../../../third_party}"
mkdir -p "$DEST"
cd "$DEST"

if [[ "$FFMPEG_SHA256" == REPLACE_* ]]; then
  echo "FATAL: FFMPEG_SHA256 placeholder in VERSION_PIN.txt" >&2; exit 1
fi
# Cached files may be truncated/corrupt (actions/cache,
# interrupted download): download to .part and move into place,
# and if SHA-256 verification below fails, delete and retry the
# whole fetch+verify up to 3 attempts before failing closed.
# Pins/fingerprint never change.
sha256_check() {
  if command -v sha256sum >/dev/null; then
    echo "${FFMPEG_SHA256}  ${FFMPEG_TARBALL}" | sha256sum -c - >/dev/null 2>&1
  else # macOS without coreutils
    echo "${FFMPEG_SHA256}  ${FFMPEG_TARBALL}" | shasum -a 256 -c - >/dev/null 2>&1
  fi
}
fetch_file() { # $1=url $2=dest
  [[ -f "$2" ]] && return 0
  curl -fsSL --retry 3 --retry-delay 2 -o "$2.part" "$1" && mv "$2.part" "$2"
}

# Isolated keyring; import release key and REQUIRE the pinned
# fingerprint, so a substituted key file cannot pass verification.
# Short socket path: gpg-agent IPC fails on long workspace paths (macOS CI).
export GNUPGHOME="$(mktemp -d /tmp/tongcut-gnupg.XXXXXX)"
chmod 700 "$GNUPGHOME"
trap 'rm -rf "$GNUPGHOME"' EXIT
curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors https://ffmpeg.org/ffmpeg-devel.asc -o ffmpeg-devel.asc
gpg --batch --quiet --import ffmpeg-devel.asc
actual_fp="$(gpg --batch --with-colons --fingerprint ffmpeg-devel@ffmpeg.org \
  | awk -F: '/^fpr:/{print $10; exit}')"
if [[ "$actual_fp" != "$FFMPEG_SIGNING_KEY_FPR" ]]; then
  echo "FATAL: signing key fingerprint $actual_fp != pinned $FFMPEG_SIGNING_KEY_FPR" >&2
  exit 1
fi
attempt=0
until fetch_file "$FFMPEG_URL" "$FFMPEG_TARBALL" \
   && fetch_file "$FFMPEG_SIG_URL" "$FFMPEG_TARBALL.asc" \
   && sha256_check; do
  attempt=$((attempt + 1))
  if [[ "$attempt" -gt 3 ]]; then
    echo "FATAL: FFmpeg tarball SHA-256 mismatch after 3 attempts" >&2
    rm -f "$FFMPEG_TARBALL" "$FFMPEG_TARBALL.asc"
    rm -rf "ffmpeg-$FFMPEG_VERSION"
    exit 1
  fi
  echo "fetch ffmpeg attempt $attempt failed verification; re-downloading" >&2
  rm -f "$FFMPEG_TARBALL" "$FFMPEG_TARBALL.asc" \
        "$FFMPEG_TARBALL.part" "$FFMPEG_TARBALL.asc.part"
  rm -rf "ffmpeg-$FFMPEG_VERSION"
done
gpg --batch --verify "$FFMPEG_TARBALL.asc" "$FFMPEG_TARBALL"
if command -v sha256sum >/dev/null; then
  echo "${FFMPEG_SHA256}  ${FFMPEG_TARBALL}" | sha256sum -c -
else # macOS without coreutils
  echo "${FFMPEG_SHA256}  ${FFMPEG_TARBALL}" | shasum -a 256 -c -
fi
if [[ ! -d "ffmpeg-$FFMPEG_VERSION" ]]; then
  tar -xf "$FFMPEG_TARBALL"
fi
echo "OK ffmpeg-$FFMPEG_VERSION verified (PGP fingerprint + SHA256) -> $DEST/ffmpeg-$FFMPEG_VERSION"
# Same pattern required for EVERY external dep before it is enabled:
# pin version+URL+SHA256 in native/ffmpeg/DEPS_PIN.txt, verify, no floating.
