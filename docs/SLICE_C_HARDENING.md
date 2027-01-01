# TongCut slice C — beauty / crash / binary-e2e hardening

Blueprint rows 4.2, 4.3, 4.4, 4.5, 8.9 (beauty real-face path),
9.4 (native crash capture), 9.7 (app-binary e2e CI), plus the
Windows MediaPipe metrics capture record. Owner approvals already
on record: MediaPipe Face Landmarker (2026-12-29), metrics
block-first/disclose-otherwise. No third-party editor code/assets.

**Real-device proof remains NOT RUN on every platform.** Nothing
below turns synthetic/emulator/CI-runner evidence into a device
claim; rows stay PARTIAL until the owner device gate runs.

## Beauty real-face path hardening

- `packages/tongcut_beauty/lib/src/frame_quality.dart`:
  - Lighting classification (low-light / overexposed / normal)
    from bounded sampled luma, inside the face box when known.
    Low-light and overexposed frames are **labelled** in the
    beauty result notes and in the panel; passes are never
    silently presented as reliable on a dark frame.
  - Face selection sanitises detector output: low-confidence,
    non-finite/invalid, tiny (<3% frame width) and duplicate
    (IoU > 0.60) faces are dropped with counted reasons;
    survivors are largest-first and capped at 4 per frame
    (multi-face cost/fps bound). Multi-face application and
    every skip are labelled in `BeautyFrameResult.notes`
    (+ `facesSkipped`, `lighting` fields).
  - No-face frames: landmark passes skipped, labelled (with the
    low-light hint when that is the likely cause); portrait
    light still applies frame-wide, as before.
- Panel (`beauty_panel.dart`) surfaces multi-face count, skip
  notes and lighting label on the real-frame preview.
- GPU shader beauty (`apps/tongcut/shaders/tongcut_beauty.frag`
  + `lib/beauty/beauty_shader.dart`): Impeller fragment program,
  edge-aware skin smoothing, ellipse-region lip/blush/eye tints,
  gentle pinch reshape, portrait light, before/after mix.
  **Preview approximation only** — export/photo still use the
  CPU reference; uniform order is drift-tested against the
  .frag; load failure returns a labelled CPU fallback.
- FPS harness (4.5):
  - `packages/tongcut_beauty/tool/beauty_fps_harness.dart` —
    synthetic host CPU-reference timings (320×180/640×360/
    1280×720, 1- and 2-face), median/p95, labelled synthetic.
  - `apps/tongcut/integration_test/beauty_fps_test.dart` — runs
    in the app binary on the Android emulator in CI
    (android-ffmpeg.yml): CPU reference, GPU shader render, and
    real MediaPipe detection on the synthetic fixture, each
    printed as `BEAUTY_FPS ...` with environment label, or
    labelled UNAVAILABLE. No fps threshold gate; emulator
    numbers are not device numbers.

## Native crash capture (9.4)

Same consent model as slice 14: OFF by default, no upload
endpoint, bounded redacted local log, share only by explicit tap.

- Dart: `lib/settings/native_crash.dart` — channel
  `au.parmtech.tongcut/native_crash`; at launch raw
  `native-crash-*.txt` files are ingested through
  `CrashReportStore.capture` (source `native`, redacted/bounded,
  next-launch notice), raw file deleted; consent off at ingest
  deletes raw uncaptured. Handler armed/disarmed with the
  Settings toggle.
- Android: uncaught Kotlin/Java exception handler (bounded
  stack, chains to previous handler). NDK signal crashes are
  **not** captured (no NDK code ships) — stated, not hidden.
- Linux: POSIX signal handlers (async-signal-safe write, then
  re-raise). Windows: SEH filter (minimal write, then
  `EXCEPTION_CONTINUE_SEARCH`). macOS/iOS: NSException handler +
  POSIX signals.
- Still NOT RUN: symbolication/grouping backend, minidumps,
  real-device crash → relaunch → share flow.

## App-binary edit/export e2e (9.7)

`lib/e2e/binary_e2e.dart`, env-gated (`TONGCUT_BINARY_E2E=1`,
marker/work-dir env; unset in normal launches): sample generate
(bundled FFmpeg) → split/trim → text → export 720p MP4 →
ffprobe asserts (h264 1280×720 + AAC, 5s duration), JSON marker
+ exit code. CI steps in flutter-ci.yml run it in the built
Linux bundle, Windows `tongcut.exe`, macOS `.app`, and iOS
simulator `Runner.app`. CI runner/simulator evidence only.

## Windows MediaPipe metrics capture

`lib/e2e/beauty_metrics_probe.dart` runs the real detector once
in the built binary; `tools/windows_metrics_capture.ps1` polls
the process's TCP connections during the run. CI capture on
2027-01-01 observed an external Google connection despite the
dead-proxy block, so the Windows block is NOT proven: the step
fails only if detection did not run and records external
connections as a loud warning; Windows metrics are disclosed
like iOS. Record/status: `docs/BEAUTY_METRICS_CAPTURE.md`.

## NOT RUN / not claimed

- Real-face accuracy, real-device beauty/fps/thermals, GPU
  shader on physical GPUs, store privacy-label submission.
- Native crash on real devices; symbolication/grouping.
- iOS app-binary timeline edit/export e2e: NOT RUN as a CI
  gate. Repeated simulator runs hang in the in-process FFmpeg
  complex-graph export (no output file, progress 0.0), with and
  without text; iOS text burn-in also refused (no drawtext in
  the bundled build). Linux/Windows/macOS binary e2e runs in
  flutter-ci; iOS simple transcode/progress/reuse is
  XCTest-proven. Fixing the in-process hang (and building the
  ass deps for iOS) is follow-up work, not claimed here.
- Signed/store builds (owner go-ahead).
