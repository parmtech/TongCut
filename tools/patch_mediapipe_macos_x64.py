#!/usr/bin/env python3
"""Abi-gated forked mediapipe_vision hook patch (slice K, 9.5).

Why: mediapipe_vision 0.7.0 ships no macos/x64 MediaPipe library
and its native-assets hook throws for the Intel slice, which made
the whole macOS app arm64-only (slice 18) — Intel Macs could not
launch TongCut at all, even though editing/export do not need
beauty. The Dart side already labels beauty unavailable on Intel
(`Abi.current()` gate in face_landmarker_service.dart, slice E),
so the only blocker is the hook throwing at build time.

What this does: after `flutter pub get`, locate the resolved
mediapipe_vision package via .dart_tool/package_config.json,
verify it is exactly the pinned version with the exact pinned
hook bytes (SHA-256), and insert one early return in
hook/build.dart:

    if (target == 'macos/x64') return;

The universal (arm64 + x86_64) build then bundles the MediaPipe
library for arm64 only; the Intel slice carries no beauty native
asset and the Abi gate keeps it from ever being loaded there.
Every other target is byte-identical in behaviour.

Fail-closed contract:
- Unknown version or hook hash -> exit 1, nothing patched. A
  mediapipe_vision upgrade must re-pin deliberately (update
  PINNED_* below after reviewing the new hook), never silently.
- Idempotent: an already-patched hook is reported and left alone.
- `--check` verifies patch state without writing.
- `--self-test` exercises patch/idempotence/refusal on fixtures.

This is a build-time patch of the pub-cache copy (like
patch-package), not a vendored fork: no third-party code is
committed, and removing the patch restores the arm64-only build.
CI runs it in every job that builds macOS release; a local
universal release build must run it after `flutter pub get`
(docs/PACKAGING_CI_DEPTH.md). Debug builds target the host arch
only and do not need it.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import sys
import tempfile

PINNED_VERSION = "0.7.0"
# SHA-256 of mediapipe_vision 0.7.0 hook/build.dart as published
# on pub.dev (verified against the resolved pub-cache copy).
PINNED_HOOK_SHA256 = (
    "5af177e4253d0598819d2c433c13e53cc8b6284da4d89af22f6a778d12e7a6d0"
)

PATCH_MARKER = "TongCut slice K (9.5) forked-hook patch"
ANCHOR = "    final target = buildTarget(code);\n"
PATCH = (
    ANCHOR
    + "    // TongCut slice K (9.5) forked-hook patch: no macos/x64\n"
    + "    // MediaPipe library exists, so bundle none for the Intel\n"
    + "    // slice of the universal app; beauty is Abi-gated off on\n"
    + "    // Intel in Dart and never loads this asset there. Applied\n"
    + "    // by tools/patch_mediapipe_macos_x64.py (pinned, fail-closed).\n"
    + "    if (target == 'macos/x64') return;\n"
)


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def patch_hook_text(text: str) -> str:
    """Returns patched hook text; raises ValueError on refusal."""
    if PATCH_MARKER in text:
        return text
    if sha256_hex(text.encode()) != PINNED_HOOK_SHA256:
        raise ValueError(
            "mediapipe_vision hook/build.dart hash mismatch: "
            f"{sha256_hex(text.encode())} != pinned {PINNED_HOOK_SHA256}. "
            "Refusing to patch an unreviewed hook; re-pin deliberately."
        )
    if text.count(ANCHOR) != 1:
        raise ValueError("hook anchor not found exactly once; refusing")
    return text.replace(ANCHOR, PATCH, 1)


def find_package_root(app_dir: pathlib.Path) -> pathlib.Path:
    config_path = app_dir / ".dart_tool" / "package_config.json"
    if not config_path.exists():
        raise ValueError(
            f"{config_path} missing; run `flutter pub get` first"
        )
    config = json.loads(config_path.read_text())
    for package in config.get("packages", []):
        if package.get("name") == "mediapipe_vision":
            root = package["rootUri"]
            if root.startswith("file://"):
                return pathlib.Path(root[len("file://"):])
            return (config_path.parent / root).resolve()
    raise ValueError("mediapipe_vision not in package_config.json")


def check_version(package_root: pathlib.Path) -> None:
    pubspec = (package_root / "pubspec.yaml").read_text()
    match = re.search(r"^version:\s*(\S+)\s*$", pubspec, re.MULTILINE)
    version = match.group(1) if match else "<unknown>"
    if version != PINNED_VERSION:
        raise ValueError(
            f"mediapipe_vision version {version} != pinned "
            f"{PINNED_VERSION}; refusing to patch. Re-pin deliberately."
        )


def run(app_dir: pathlib.Path, check_only: bool) -> int:
    try:
        root = find_package_root(app_dir)
        check_version(root)
        hook = root / "hook" / "build.dart"
        text = hook.read_text()
        if PATCH_MARKER in text:
            print(f"OK mediapipe hook already patched ({hook})")
            return 0
        patched = patch_hook_text(text)
    except (OSError, ValueError, KeyError, json.JSONDecodeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    if check_only:
        print(
            "ERROR: mediapipe hook is NOT patched; universal macOS "
            "build would fail on the Intel slice. Run "
            "tools/patch_mediapipe_macos_x64.py after flutter pub get.",
            file=sys.stderr,
        )
        return 1
    hook.write_text(patched)
    print(
        f"OK patched mediapipe_vision {PINNED_VERSION} hook for "
        f"macos/x64 no-beauty slice ({hook})"
    )
    return 0


def self_test() -> int:
    failures = []

    def check(name: str, condition: bool) -> None:
        print(f"{'PASS' if condition else 'FAIL'} {name}")
        if not condition:
            failures.append(name)

    # Fixture: the real pinned hook is not available in a bare
    # checkout, so exercise the refusal paths + patch shape with a
    # synthetic hook whose hash we pin temporarily.
    global PINNED_HOOK_SHA256
    fixture = (
        "void main() async {\n"
        "  await build(arguments, (input, output) async {\n"
        + ANCHOR
        + "    requireFamilyRuntime('vision', target);\n"
        "  });\n}\n"
    )
    saved = PINNED_HOOK_SHA256
    PINNED_HOOK_SHA256 = sha256_hex(fixture.encode())
    try:
        patched = patch_hook_text(fixture)
        check("patch inserts macos/x64 early return",
              "if (target == 'macos/x64') return;" in patched)
        check("patch is idempotent", patch_hook_text(patched) == patched)
        check("patch keeps the rest of the hook",
              "requireFamilyRuntime('vision', target);" in patched)
        try:
            patch_hook_text(fixture + "// tampered\n")
            check("tampered hook refused", False)
        except ValueError:
            check("tampered hook refused", True)
    finally:
        PINNED_HOOK_SHA256 = saved

    with tempfile.TemporaryDirectory() as tmp:
        app = pathlib.Path(tmp)
        (app / ".dart_tool").mkdir()
        pkg = app / "mediapipe_vision"
        (pkg / "hook").mkdir(parents=True)
        (pkg / "pubspec.yaml").write_text(
            "name: mediapipe_vision\nversion: 9.9.9\n"
        )
        (pkg / "hook" / "build.dart").write_text(fixture)
        (app / ".dart_tool" / "package_config.json").write_text(json.dumps({
            "packages": [{
                "name": "mediapipe_vision",
                "rootUri": pkg.as_uri(),
            }],
        }))
        check("wrong version refused", run(app, check_only=False) == 1)
        check("missing package_config refused",
              run(pathlib.Path(tmp) / "nope", check_only=False) == 1)

    print(f"self-test: {len(failures)} failure(s)")
    return 1 if failures else 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--app-dir",
        default="apps/tongcut",
        help="Flutter app dir containing .dart_tool/package_config.json",
    )
    parser.add_argument("--check", action="store_true",
                        help="verify patch state, write nothing")
    parser.add_argument("--self-test", action="store_true",
                        help="run fixture self-tests and exit")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    return run(pathlib.Path(args.app_dir), check_only=args.check)


if __name__ == "__main__":
    raise SystemExit(main())
