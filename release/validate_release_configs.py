#!/usr/bin/env python3
"""Validate TongCut release configs (I4). Stdlib only, run from repo root.

Checks: required files exist, no credential-looking values committed,
signing templates contain placeholders only, ExportOptions examples
parse, release workflow is manual-only and contains no store-upload
command, device matrix keeps honest NOT RUN cells, store pack keeps
the owner go-ahead gate. Exit 1 on any failure.
"""
import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
failures = []
checks = 0


def check(name, ok):
    global checks
    checks += 1
    if not ok:
        failures.append(name)
        print(f"FAIL: {name}")


def read(rel):
    p = ROOT / rel
    return p.read_text(errors="replace") if p.exists() else ""


REQUIRED = [
    "release/SIGNING.md",
    "release/store/README.md",
    "release/store/google-play/data-safety.md",
    "release/store/app-store/privacy-and-review.md",
    "release/linux/au.parmtech.tongcut.desktop",
    "release/linux/au.parmtech.tongcut.metainfo.xml",
    "release/linux/au.parmtech.TongCut.yml",
    "release/windows/tongcut.iss",
    "release/macos/package-dmg.sh",
    "apps/tongcut/android/key.properties.example",
    "apps/tongcut/ios/ExportOptions.plist.example",
    "apps/tongcut/macos/ExportOptions.plist.example",
    ".github/workflows/release-builds.yml",
    "docs/DEVICE_MATRIX.md",
    "docs/BEAUTY_PIPELINE.md",
]
for rel in REQUIRED:
    check(f"exists {rel}", (ROOT / rel).exists())

# No credential material anywhere in the release/config surface.
SECRET_PATTERNS = [
    r"-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----",
    r"(?i)(storePassword|keyPassword|password)[ \t]*=[ \t]*[\"']?(?!REPLACE|OWNER|release|keystore|signingValue|System|\$|\{)[A-Za-z0-9!@#%^&*]{8,}",
    r"AKIA[0-9A-Z]{16}",
]
scan_roots = ["release", ".github/workflows", "apps/tongcut/android",
              "apps/tongcut/ios", "apps/tongcut/macos", "docs"]
for root in scan_roots:
    for p in (ROOT / root).rglob("*"):
        if not p.is_file() or p.suffix in {".png", ".ico", ".jar"}:
            continue
        if p.name == "validate_release_configs.py":
            continue
        text = p.read_text(errors="replace")
        for pat in SECRET_PATTERNS:
            check(f"no secret pattern in {p.relative_to(ROOT)}",
                  not re.search(pat, text))
        check(f"no keystore/cert file {p.relative_to(ROOT)}",
              p.suffix not in {".jks", ".keystore", ".p12", ".pfx",
                               ".mobileprovision", ".p8"})

# Templates hold placeholders only.
kp = read("apps/tongcut/android/key.properties.example")
check("key.properties.example placeholders",
      "REPLACE_FROM_PASSWORD_MANAGER" in kp and "outside/repo" in kp)
for rel in ["apps/tongcut/ios/ExportOptions.plist.example",
            "apps/tongcut/macos/ExportOptions.plist.example"]:
    try:
        data = plistlib.loads((ROOT / rel).read_bytes())
        check(f"{rel} parses, placeholder team",
              data.get("teamID") == "OWNER_TEAM_ID")
    except Exception as exc:  # noqa: BLE001
        check(f"{rel} parses ({exc})", False)

# Gradle signing is env/key.properties driven and fail-closed capable.
gradle = read("apps/tongcut/android/app/build.gradle.kts")
check("gradle reads key.properties", "key.properties" in gradle)
check("gradle env fallback", "TONGCUT_KEYSTORE_PATH" in gradle)
check("gradle fail-closed flag", "TONGCUT_REQUIRE_RELEASE_SIGNING" in gradle)
check("gradle no hardcoded password",
      not re.search(r'storePassword\s*=\s*"', gradle))

# Release workflow: manual only, secret names only, no store upload.
wf = read(".github/workflows/release-builds.yml")
check("release workflow manual only",
      "workflow_dispatch" in wf and "pull_request" not in wf
      and not re.search(r"^\s*push:", wf, re.M))
for name in ["ANDROID_KEYSTORE_BASE64", "ANDROID_KEYSTORE_PASSWORD",
             "ANDROID_KEY_ALIAS", "ANDROID_KEY_PASSWORD", "APPLE_TEAM_ID",
             "APPLE_CERTIFICATE_BASE64", "WINDOWS_CERT_BASE64"]:
    check(f"workflow references secret name {name}",
          f"secrets.{name}" in wf)
for forbidden in ["fastlane supply", "upload_to_play_store",
                  "altool --upload", "notarytool submit",
                  "xcrun altool", "appcenter", "firebase"]:
    check(f"workflow has no store upload: {forbidden}",
          forbidden not in wf)
check("workflow labels unsigned artefacts", "UNSIGNED" in wf)

# Desktop release jobs stage + verify the bundled LGPL FFmpeg and
# fail closed without it (N5a): each desktop job section must carry
# the staging script, the require flag and the bundle verifier, so
# a desktop release artefact can never silently ship without its
# FFmpeg. (The workflow itself is manual-only; this static check is
# what PR CI can prove. Running it is owner-dispatched.)
def job_section(name):
    marker = f"\n  {name}:\n"
    start = wf.find(marker)
    if start < 0:
        return ""
    rest = wf[start + len(marker):]
    nxt = re.search(r"\n  [a-z]+:\n", rest)
    return rest[:nxt.start()] if nxt else rest


for platform in ["macos", "windows", "linux"]:
    section = job_section(platform)
    check(f"release {platform} job exists", bool(section))
    check(f"release {platform} stages desktop FFmpeg",
          f"stage-desktop.sh {platform}" in section)
    check(f"release {platform} requires bundled FFmpeg (fail closed)",
          "TONGCUT_REQUIRE_BUNDLED_FFMPEG: 'true'" in section)
    check(f"release {platform} verifies in-bundle FFmpeg",
          "verify-desktop-bundle.sh" in section)
    check(f"release {platform} licence-gates FFmpeg build",
          "check-no-gpl.sh" in section)

# iOS release job stages the bundled FFmpeg XCFrameworks exactly
# like the ios-ffmpeg.yml CI proof job (packaging slice): pinned
# fetch, device+simulator build, stage-ios.sh, require flag on the
# IPA build (embed phase fails closed without frameworks), and an
# in-IPA verification step. Without these the signed IPA would
# ship UI-only with media calls failing at runtime.
ios_section = job_section("ios")
check("release ios job exists", bool(ios_section))
check("release ios fetches pinned FFmpeg",
      "fetch-verify.sh" in ios_section)
check("release ios builds device+simulator FFmpeg",
      "TC_IOS_SLICES: device-arm64 sim-arm64" in ios_section
      and "build-ios.sh --with-programs" in ios_section)
check("release ios stages XCFrameworks",
      "stage-ios.sh device-arm64 sim-arm64" in ios_section)
check("release ios requires bundled FFmpeg (fail closed)",
      "TONGCUT_REQUIRE_BUNDLED_FFMPEG: '1'" in ios_section)
check("release ios licence-gates FFmpeg build",
      "check-no-gpl.sh" in ios_section)
check("release ios verifies frameworks inside IPA",
      "Verify bundled FFmpeg inside the IPA" in ios_section
      and "TongCutFFmpeg" in ios_section
      and "$APP/Frameworks/$name.framework/$name" in ios_section
      and "ffmpeg-licence/LICENCE_NOTICES.md" in ios_section)
# Staging must precede the IPA build it feeds.
check("release ios stages before IPA build",
      0 <= ios_section.find("stage-ios.sh")
      < ios_section.find("flutter build ipa"))

# macOS release job builds the pinned external deps from
# DEPS_PIN.txt (build-deps-macos.sh) instead of shipping the
# reduced native+VideoToolbox-only bundle, and proves a software
# encoder from those deps in-bundle.
macos_section = job_section("macos")
check("release macos builds pinned deps",
      "build-deps-macos.sh" in macos_section
      and "check-deps-pin.sh" in macos_section)
check("release macos passes deps prefix to FFmpeg build + staging",
      macos_section.count("TC_DEPS_PREFIX=") >= 2)
check("release macos verifies software encoder in-bundle",
      "verify-desktop-bundle.sh" in macos_section
      and "libopenh264" in macos_section)
check("release macos deps builder script exists",
      (ROOT / "native/ffmpeg/scripts/build-deps-macos.sh").exists())

# Slice 15 built a universal macOS bundle; slice 18 made the
# app arm64-only (mediapipe_vision ships no macos/x64 library
# and its hook threw for Intel slices); slice K restores the
# universal app via the pinned hook patch (beauty arm64-only,
# Abi-gated off on Intel). The universal verifier asserts every
# Mach-O universal except the arm64-only MediaPipe library.
# Linux release deps come from pinned sources, not distro
# codec packages.
check("release macos builds universal ffmpeg, universal app",
      'TC_MACOS_ARCHS="arm64 x86_64"' in macos_section
      and "make-universal-macos.sh" in macos_section
      and "verify-universal-macos.sh" in macos_section
      and "patch_mediapipe_macos_x64.py" in macos_section)
check("release macos universal scripts exist",
      (ROOT / "native/ffmpeg/scripts/make-universal-macos.sh").exists()
      and (ROOT / "native/ffmpeg/scripts/verify-universal-macos.sh").exists()
      and (ROOT / "tools/patch_mediapipe_macos_x64.py").exists())
linux_section = job_section("linux")
check("release linux builds pinned deps from source",
      "build-deps-linux.sh" in linux_section
      and "check-deps-pin.sh" in linux_section)
check("release linux installs no distro codec -dev packages",
      "libopus-dev" not in linux_section
      and "libvpx-dev" not in linux_section
      and "libopenh264-dev" not in linux_section)
check("release linux deps builder script exists",
      (ROOT / "native/ffmpeg/scripts/build-deps-linux.sh").exists())

# Honesty gates.
matrix = read("docs/DEVICE_MATRIX.md")
check("device matrix has NOT RUN cells", matrix.count("NOT RUN") >= 10)
check("device matrix covers 5 platforms",
      all(s in matrix for s in ["Android", "iPhone", "Windows", "Mac",
                                "Linux"]))
signing = read("release/SIGNING.md")
check("signing doc owner go-ahead gate",
      "only on the owner's explicit go-ahead" in signing)
check("signing doc secret names table",
      "ANDROID_KEYSTORE_BASE64" in signing and "APPLE_TEAM_ID" in signing)
store = read("release/store/README.md")
check("store pack go-ahead gate", "owner go-ahead" in store)
beauty = read("docs/BEAUTY_PIPELINE.md")
check("beauty doc NOT RUN honesty", "NOT RUN" in beauty
      and "no model chosen" in beauty)

# .gitignore covers signing secrets.
gi = read(".gitignore")
for pat in ["key.properties", "*.p12", "*.pfx", "*.mobileprovision",
            "ExportOptions.plist"]:
    check(f".gitignore covers {pat}", pat in gi)

print(f"passed={checks - len(failures)} failed={len(failures)}")
sys.exit(1 if failures else 0)
