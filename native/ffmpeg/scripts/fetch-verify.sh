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
[[ -f "$FFMPEG_TARBALL" ]] || curl -fsSLO "$FFMPEG_URL"
[[ -f "$FFMPEG_TARBALL.asc" ]] || curl -fsSLO "$FFMPEG_SIG_URL"

# Isolated keyring; import release key and REQUIRE the pinned
# fingerprint, so a substituted key file cannot pass verification.
# Short socket path: gpg-agent IPC fails on long workspace paths (macOS CI).
export GNUPGHOME="$(mktemp -d /tmp/tongcut-gnupg.XXXXXX)"
chmod 700 "$GNUPGHOME"
trap 'rm -rf "$GNUPGHOME"' EXIT
curl -fsSL https://ffmpeg.org/ffmpeg-devel.asc -o ffmpeg-devel.asc
gpg --batch --quiet --import ffmpeg-devel.asc
actual_fp="$(gpg --batch --with-colons --fingerprint ffmpeg-devel@ffmpeg.org \
  | awk -F: '/^fpr:/{print $10; exit}')"
if [[ "$actual_fp" != "$FFMPEG_SIGNING_KEY_FPR" ]]; then
  echo "FATAL: signing key fingerprint $actual_fp != pinned $FFMPEG_SIGNING_KEY_FPR" >&2
  exit 1
fi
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
