# Packaging / CI depth (slice 15, blueprint 9.5, 9.6, 9.7, 9.8, 9.10)

Owner order: whole code per blueprint first, physical-device
testing after. Everything here is CI/host evidence; no cell in
`docs/DEVICE_MATRIX.md` changes state because of this slice.

## 9.5 Universal macOS bundle (arm64 + x86_64)

- `native/ffmpeg/scripts/build-deps-macos.sh <arch>` now
  cross-compiles the non-host arch (clang `-arch`, a generated
  meson cross file, autotools `--host=<arch>-apple-darwin`,
  CMake `CMAKE_OSX_ARCHITECTURES`). Previously it refused
  non-host archs.
- CI (`flutter-ci` **build-macos-ios**, `release-builds` **macos**)
  builds pinned deps + FFmpeg for **both** archs,
  `scripts/make-universal-macos.sh` lipo-merges the FFmpeg and
  deps prefixes (fail-closed: a file present for one arch only,
  or a non-Mach-O file differing between archs, aborts), and
  `stage-desktop.sh macos <universal-prefix>` stages the
  universal bundle (its `otool -L` closure now parses fat
  binaries per-arch).
- `scripts/verify-universal-macos.sh <tongcut.app>` asserts
  **every** shipped Mach-O — app executable, framework binaries,
  bundled `ffmpeg`/`ffprobe` and every bundled dylib — contains
  both `arm64` and `x86_64` (`lipo -archs`), failing closed and
  naming any single-arch file.
- Honest scope: only the host-arch slice executes in CI
  (in-bundle `libopenh264` + `h264_videotoolbox` encodes and the
  launch smoke). The other slice is compile/link/arch-asserted,
  **not executed** — there is no runner of that arch. Signed/
  notarized release remains owner-gated.

### Slice E update (9.5 honest gate)

The universal app did not survive slice 18 (no macos/x64
MediaPipe library; hook throws), so the shipped macOS app is
arm64-only and Intel Macs are unsupported. Slice E completes
the honest gate instead of an Intel fallback: beauty is
labelled unavailable on Intel (Abi-gated eligibility), the
release artifact and DMG are named `arm64`, `package-dmg.sh`
refuses non-arm64-only apps, and `verify-macos-arm64.sh`
states Intel unsupported. Row 9.5 stays PARTIAL; a universal
app without beauty would need a forked mediapipe_vision hook.
Detail: docs/SLICE_E_IOS_TEXT_HANG.md.

### Slice K update (9.5 Intel fallback, universal without beauty)

The forked-hook route slice E deferred is implemented as a
pinned build-time patch, not a vendored fork:
`tools/patch_mediapipe_macos_x64.py` runs after `flutter pub get`
in every CI job that builds macOS release (`flutter-ci`,
`release-builds`, `beauty-metrics-capture`), verifies
mediapipe_vision is exactly 0.7.0 with the exact pinned
`hook/build.dart` SHA-256, and inserts
`if (target == 'macos/x64') return;` so the universal build
bundles the MediaPipe library for arm64 only instead of
throwing. Unknown version/hash fails closed — an upgrade must
re-pin deliberately. `AppInfo.xcconfig` is
`ARCHS = arm64 x86_64` again; without the patch a release build
fails closed in the hook (never a silent single-arch ship), so
local universal builds run the patcher after `pub get` (debug
builds are host-arch only and do not need it). Beauty on Intel
stays labelled unavailable via the Dart Abi gate; editing and
export work. `verify-universal-macos.sh` asserts every Mach-O
universal **except** the MediaPipe library, which must be
present and arm64-only (an x86_64 MediaPipe slice or a missing
arm64 one fails closed). Release artifact/DMG are named
`universal`; `package-dmg.sh` refuses non-universal apps.
Honest scope unchanged: CI executes only the host (arm64)
slice; the Intel slice is compile/link/arch-asserted, **not
executed** — no Intel runner, no real Intel Mac run (NOT RUN),
signed/notarized still owner-gated. Row 9.5 stays PARTIAL until
the universal build runs green in CI and an Intel execution
proof exists.

## 9.6 Linux pinned-deps source build

- New `native/ffmpeg/scripts/build-deps-linux.sh`: freetype,
  fribidi, harfbuzz, libass, lame, opus, openh264, kvazaar,
  libvpx, SVT-AV1, dav1d, libwebp and zlib built from the
  `DEPS_PIN.txt` tarballs (SHA-256 verified fail-closed) into
  `third_party/deps/linux`, pkg-config-isolated from distro
  libraries, with a marker (deps + arch + pin-file hash) so CI
  cache hits are verified no-ops. CI caches the prefix keyed on
  `DEPS_PIN.txt` + the build script.
- `flutter-ci` (analyze-test shards + **build-linux**),
  `ffmpeg-ci` **linux-lgpl-build** and `release-builds` **linux**
  no longer install distro codec `-dev` packages; FFmpeg builds
  against the pinned prefix and `check-no-gpl.sh` still gates.
- Documented exceptions (not source-built, by design):
  - **libva/libdrm** — the host VAAPI GPU-driver interface; the
    driver must come from the user's system, so pinning libva
    would not remove the dependency. CI installs the headers,
    `stage-desktop.sh` bundles the `.so` closure so the binary
    starts without a VAAPI stack, and the VAAPI encode trial
    stays recorded-not-required on GPU-less runners.
  - **glibc/libstdc++/GTK/X11** — OS libraries, never bundled.
  - **aom / nv-codec-headers / libvpl / amf-headers** — not in
    the Linux default dep set (SVT-AV1 + dav1d cover AV1;
    NVENC/QSV stay opt-in via `build-deps-pinned.sh`).
- Windows MSYS2 codec packages remain the one platform still on
  recorded package versions (see `DEPS_PIN.txt` header).

## 9.7 App-binary e2e in CI (launch / first frame)

The `TONGCUT_HEADLESS_SMOKE=1` hook in `lib/main.dart` now also
writes `TONGCUT_SMOKE_MARKER_FILE` when set (GUI binaries whose
stdout CI cannot capture). New CI steps, each timeout-bounded
with `::error::` log tails:

| Binary | Where | Proof |
|---|---|---|
| Linux bundle | `flutter-ci` **build-linux** (existing) | Xvfb launch, first frame, exit 0 |
| macOS `.app` | `flutter-ci` **build-macos-ios** | universal app executable launch, first frame, exit 0 (host arch) |
| Windows `tongcut.exe` | `flutter-ci` **build-windows** | launch, first frame, exit 0, marker file |
| iOS simulator `Runner.app` | `flutter-ci` **build-macos-ios** | simulator install + launch (`SIMCTL_CHILD_` env), first-frame marker in app container |

Honest scope: launch/first-frame only. Not device proof, not an
edit/export proof from those binaries (host e2e + Android
emulator + iOS XCTest carry that), not a share-destination proof.

## 9.8 Golden pixel tests + core coverage gate

- `apps/tongcut/test/golden_pixel_test.dart` pixel-compares
  three deterministic renders (palette/chrome, timeline strip,
  export options — real theme/tokens/widgets, bundled Noto Sans,
  fixed sizes) against committed goldens in
  `apps/tongcut/test/goldens/`, in the `flutter-ci` **golden**
  job. Tolerance: mean absolute channel diff ≤ 1.5/255 and
  ≤ 0.5% of pixels differing by > 16 in any channel — catches
  blank/colour/layout breakage, tolerates anti-aliasing. On
  failure, actual/golden/diff PNGs upload as the `golden-diffs`
  artifact. Env-gated (`TONGCUT_GOLDEN=1`) so the sharded suite
  skips rasterisation; the comparator unit tests always run.
  Regenerate with `TONGCUT_GOLDEN_UPDATE=1` and review the images.
- `tongcut_core` coverage gate (`core-ci` **core-coverage** job,
  `tools/coverage/core_coverage.sh`): the package's own test
  runner under the Dart VM service, `package:coverage` pinned
  (1.16.2), lcov for `lib/` only, floor in
  `tools/coverage/core_coverage_floor.txt`.
  **Measured 2026-12-29 (local, this slice): 90.76% line
  coverage (2003/2207 lib lines), core tests 96/96, 545
  assertions. Floor set to 90.0%.** The blueprint's "core 90%+"
  is claimed only because the measurement reaches it; raise the
  floor only with a new measurement. Lowest files at measure
  time: `ai_provider.dart` 65.71%, `effect_plugin.dart` 68.69%
  (hooks/API surface), `json_helpers.dart` 80.00%.

## 9.10 Windows / Linux native share

- **Windows**: real share UI via WinRT `DataTransferManager`
  interop for unpackaged desktop apps
  (`apps/tongcut/windows/runner/share_windows.cpp`:
  `IDataTransferManagerInterop::GetForWindow` +
  `ShowShareUIForWindow`, file handed over as a `StorageFile`
  under a `DataRequested` deferral). Success means the sheet was
  shown, never that the file was sent. Any failure returns an
  error and Dart runs the Explorer-select + clipboard fallback,
  saying the sheet did not open.
- **Linux**: no native share sheet exists to wire.
  xdg-desktop-portal has no share interface (checked this
  slice: Email, OpenURI and FileTransfer are the nearest, and
  none is a share sheet — Email would mislabel a mail compose
  as sharing). The folder + clipboard fallback stays, stated
  plainly in the result message. Revisit if a portal share
  interface lands.
- Real share destinations on Windows/Linux hardware: **NOT RUN**
  (CI compiles the Windows runner and launch-smokes the binary;
  the Dart contract/fallback paths are unit-tested).

## NOT RUN / not claimed

- Real-device runs, signed/store builds, notarization (owner
  gates, unchanged).
- x86_64 macOS slice execution; Windows share destination;
  VAAPI/NVENC/QSV/AMF hardware encode on real GPUs.
- Any percentage: recount is slice 17.
