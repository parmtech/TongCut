#!/usr/bin/env python3
"""Fetch the pinned MediaPipe Face Landmarker model at build time.

Slice 18 beauty model delivery. The model file
(``face_landmarker.task`` float16 v1, 3,758,596 bytes) is NOT
committed to git: the upload path used for this repo rejects the
3.7 MB blob (HTTP 500 on blob upload), so -- same pattern as the
pinned FFmpeg deps (``native/ffmpeg/scripts/fetch-verify.sh``) --
it is fetched at build time from Google's own storage, verified
against the exact pinned size + SHA-256 below, and only then
placed at ``apps/tongcut/assets/mediapipe/face_landmarker.task``
(git-ignored), where Flutter bundles it into the app as an asset.

The app itself never downloads the model at runtime
(``ModelStore.allowDownloads = false`` in
``lib/beauty/face_landmarker_service.dart``) and re-verifies size
+ SHA-256 before first inference, failing closed (beauty labelled
unavailable) on mismatch. So the pin is checked twice: here at
fetch time and in-app before inference. Offline-first at runtime
is unchanged; only building/testing needs this one fetch (or an
already-fetched, valid copy).

Licence record: ``docs/BEAUTY_MODEL_LICENCES.md`` (Apache-2.0 code
+ weights, owner-approved 2026-12-29). Notices ship in
``apps/tongcut/assets/mediapipe/licences/``.

Usage (from anywhere; paths resolve from this script's location):

    python3 tools/fetch_beauty_model.py            # fetch if needed
    python tools/fetch_beauty_model.py             # Windows
    python3 tools/fetch_beauty_model.py --check    # verify only
    python3 tools/fetch_beauty_model.py --from-file /path/to/copy

Behaviour, fail-closed throughout:

- Destination already present and valid (exact size + SHA-256):
  no-op, exit 0 (idempotent; no network needed).
- Destination present but invalid: re-fetch to a ``.part`` file,
  verify, atomically replace. If that fails, the invalid file is
  removed so no bad asset can be bundled, and exit is non-zero.
- Downloaded bytes are verified in the ``.part`` file before the
  atomic move into place; a size/SHA-256 mismatch never lands at
  the destination. Download is retried up to 3 attempts (network
  flakes), then fails closed.
- ``--from-file`` installs a local copy instead of downloading
  (offline/air-gapped builds); the same pin verification applies.
- ``--check`` verifies the destination only and never downloads.

Stdlib only, so it runs on Linux/macOS/Windows CI runners and
developer machines with no extra setup.
"""

import argparse
import hashlib
import os
import pathlib
import shutil
import sys
import urllib.request

# Pinned model identity. Changing any of these is a licence-record
# change: update docs/BEAUTY_MODEL_LICENCES.md, the in-app record
# (packages/tongcut_beauty mediaPipeFaceLandmarkerRecord) and the
# bundled MODEL_NOTICES.md in the same change.
MODEL_URL = (
    "https://storage.googleapis.com/mediapipe-models/face_landmarker/"
    "face_landmarker/float16/1/face_landmarker.task"
)
MODEL_BYTES = 3758596
MODEL_SHA256 = (
    "64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff"
)
MODEL_RELATIVE_DEST = pathlib.Path(
    "apps", "tongcut", "assets", "mediapipe", "face_landmarker.task"
)
MAX_ATTEMPTS = 3


def repo_root():
    return pathlib.Path(__file__).resolve().parent.parent


def verify(path):
    """Return (ok, detail) for exact pinned size + SHA-256."""
    try:
        size = path.stat().st_size
    except OSError as exc:
        return False, "cannot stat %s: %s" % (path, exc)
    if size != MODEL_BYTES:
        return False, "size %d != pinned %d" % (size, MODEL_BYTES)
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    actual = digest.hexdigest()
    if actual != MODEL_SHA256:
        return False, "sha256 %s != pinned %s" % (actual, MODEL_SHA256)
    return True, "size %d sha256 %s" % (size, actual)


def download(url, part_path):
    request = urllib.request.Request(
        url, headers={"User-Agent": "TongCut-build-fetch/1.0"}
    )
    with urllib.request.urlopen(request, timeout=120) as response:
        with part_path.open("wb") as handle:
            shutil.copyfileobj(response, handle, length=1024 * 1024)


def install_verified(source_path, dest):
    """Verify source_path against the pin, then move it to dest."""
    ok, detail = verify(source_path)
    if not ok:
        raise ValueError("verification failed: %s" % detail)
    os.replace(str(source_path), str(dest))


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Fetch + verify the pinned face_landmarker.task "
        "beauty model (build-time only; never a runtime download)."
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="verify the destination only; never download",
    )
    parser.add_argument(
        "--from-file",
        metavar="PATH",
        help="install a local copy (still pin-verified) "
        "instead of downloading",
    )
    parser.add_argument(
        "--dest",
        metavar="PATH",
        help="destination path (default: %s in the repo)"
        % MODEL_RELATIVE_DEST,
    )
    args = parser.parse_args(argv)

    dest = (
        pathlib.Path(args.dest)
        if args.dest
        else repo_root() / MODEL_RELATIVE_DEST
    )

    if dest.is_file():
        ok, detail = verify(dest)
        if ok:
            print("OK beauty model already present + verified: %s (%s)"
                  % (dest, detail))
            return 0
        if args.check:
            print("FAIL beauty model present but invalid: %s (%s)"
                  % (dest, detail), file=sys.stderr)
            return 1
        print("beauty model present but invalid (%s); re-fetching"
              % detail, file=sys.stderr)
    elif args.check:
        print("FAIL beauty model missing: %s (run without --check "
              "to fetch it at build time)" % dest, file=sys.stderr)
        return 1

    dest.parent.mkdir(parents=True, exist_ok=True)
    part = dest.with_name(dest.name + ".part")

    try:
        if args.from_file:
            source = pathlib.Path(args.from_file)
            if not source.is_file():
                print("FAIL --from-file not found: %s" % source,
                      file=sys.stderr)
                return 1
            shutil.copyfile(str(source), str(part))
            install_verified(part, dest)
        else:
            last_error = None
            for attempt in range(1, MAX_ATTEMPTS + 1):
                try:
                    print("fetching pinned beauty model (attempt %d/%d): %s"
                          % (attempt, MAX_ATTEMPTS, MODEL_URL))
                    download(MODEL_URL, part)
                    install_verified(part, dest)
                    last_error = None
                    break
                except Exception as exc:  # network or verification
                    last_error = exc
                    print("attempt %d failed: %s" % (attempt, exc),
                          file=sys.stderr)
                    try:
                        part.unlink()
                    except OSError:
                        pass
            if last_error is not None:
                raise RuntimeError(
                    "beauty model fetch failed after %d attempts: %s"
                    % (MAX_ATTEMPTS, last_error)
                )
    except Exception as exc:
        # Fail closed: never leave an invalid destination behind for
        # a later build step to bundle.
        for path in (part, dest):
            try:
                if path.is_file() and not verify(path)[0]:
                    path.unlink()
            except OSError:
                pass
        print("FAIL %s" % exc, file=sys.stderr)
        return 1

    ok, detail = verify(dest)
    if not ok:  # belt and braces; install_verified already checked
        print("FAIL installed beauty model does not verify: %s" % detail,
              file=sys.stderr)
        return 1
    print("OK beauty model fetched + verified: %s (%s)" % (dest, detail))
    return 0


if __name__ == "__main__":
    sys.exit(main())
