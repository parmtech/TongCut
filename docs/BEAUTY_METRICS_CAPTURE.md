# TongCut — MediaPipe metrics block: capture record (slice 20)

Owner direction (2026-12-29, Ramanpreet): use MediaPipe Face
Landmarker; first try to disable/block Google usage metrics and
verify; if they cannot be blocked, disclose clearly. Metrics
going to Google was approved as the fallback. This document is
the verification record for the desktop block. It does not
claim "nothing leaves the device" on any platform.

## Background

Google's MediaPipe Tasks privacy notice (last modified
2026-06-05) says input data is processed on-device and not sent
to Google, but the Tasks APIs send performance/utilisation
metrics to Google, with consent responsibility on the app
developer. `mediapipe_vision` 0.7.0 exposes no opt-out/disable
API (checked: no telemetry/metrics setting in its Dart API).

## Mechanism

`blockMediaPipeMetricsOnDesktop()` in
`apps/tongcut/lib/beauty/face_landmarker_service.dart`, called
in `_ensureTask()` before `FaceLandmarker.create`: on desktop
(Linux/Windows/macOS) the app sets its own process proxy
environment (`https_proxy`, `http_proxy`, `HTTPS_PROXY`,
`HTTP_PROXY`, `ALL_PROXY`, `all_proxy`) to the dead loopback
address `http://127.0.0.1:9` via libc `setenv` (POSIX) /
`_putenv_s` (Windows), and clears `no_proxy`/`NO_PROXY` so a
pre-existing bypass list cannot route the metrics host around
it. TongCut has no network features, so nothing else in the
process needs a proxy. Libc return codes are checked; where
the proxy block is the only block (Linux/Windows) and it
cannot be applied, beauty fails closed with a labelled reason
instead of starting the runtime unblocked. On macOS the
sandbox (no network-client entitlement) is the primary block
and the proxy block is belt-and-braces.

## Capture evidence

### Original verification (parallel slice-18 worker, 2026-12-29)

Linux x64 test build, strace network capture, alternate beauty
implementation (not landed wholesale; slice 20 extracts only
this mechanism onto the landed slice-18 code):

1. Unblocked: creating the landmarker and detecting opened a
   TLS connection to `play.googleapis.com:443` (~475-byte
   payload) — metrics confirmed. Detection on the synthetic
   fixture face returned 1 face / 478 landmarks; a blank frame
   returned 0 faces.
2. Blocked: with the process proxy environment pointed at
   `http://127.0.0.1:9` (externally, and via in-process
   `setenv` before `FaceLandmarker.create`), no external
   connection was made and detection still returned 478
   landmarks (blank: 0).

### Re-run on the landed code + slice 20 (2026-12-31)

Linux x64 host, scratch tree = landed slice-18 files overlaid
with the slice-20 staged files, model asset present
(SHA-256-pinned, as landed). A scratch-only test (not shipped)
created the real `MediaPipeBeautyDetector` and ran detection
on the synthetic fixture image under
`strace -f -e trace=network`:

- Detection result: `faces=1, unavailable=null` — the real
  runtime started and detected with the block applied.
- Capture: 10 `connect()` calls with `AF_INET`, **all** to
  `127.0.0.1`; zero external destinations. One connect was to
  `127.0.0.1:9` — the metrics client attempting the dead
  proxy and getting nowhere, which is the block working, not
  egress. (Other loopback connects are the Flutter test
  harness.)
- No unblocked control was re-run in slice 20 (that would
  deliberately let metrics egress again); the unblocked
  baseline above stands as recorded by the slice-18 worker.

Unit-level proof that the block is applied to the native
process environment ships as
`apps/tongcut/test/beauty_metrics_block_test.dart` (sets the
dead proxy, reads it back via libc `getenv`, bypass list
cleared, disclosure wording asserted).

## Per-platform status

- **Android**: blocked — no `INTERNET` permission. Verify on
  the release build's merged manifest before submission.
- **macOS**: blocked — release sandbox has no network-client
  entitlement, plus the desktop proxy block. Capture NOT RUN
  on macOS.
- **Linux**: blocked by the proxy mechanism, capture-verified
  on a Linux test build (above).
- **Windows**: same proxy mechanism via `_putenv_s`, fails
  closed if it cannot be applied. Slice C adds the capture
  proof to CI: `tools/windows_metrics_capture.ps1` launches the
  built `tongcut.exe` with `TONGCUT_BEAUTY_METRICS_PROBE=1`
  (real detector run on a synthetic fixture,
  `lib/e2e/beauty_metrics_probe.dart`) while polling the
  process's TCP connections, and passes only if detection ran
  and no non-loopback connection was observed. Do not claim
  proven blocked on Windows until that CI step has run green;
  a detector-unavailable result fails the step honestly rather
  than passing as blocked.
- **iOS**: no equivalent block exists (apps may use the
  network without an entitlement). Metrics may be sent to
  Google when beauty is used on iOS. Disclosed in
  `docs/PRIVACY.md` and in-app. Photos/video/landmarks are
  never sent on any platform.

## Store declarations (re-verify at submission)

- Google Play Data safety: Android build has no INTERNET
  permission, so metrics cannot leave the device on Android;
  re-check the merged manifest of the submitted AAB.
- Apple privacy labels: do **not** declare "Data Not
  Collected" while iOS beauty can send Google
  performance/utilisation metrics; declare under the closest
  App Store Connect category at submission time. macOS
  sandbox blocks the connection; declare per the macOS build.
- Microsoft Store / Flathub: disclose the same metrics
  behaviour; desktop proxy block applies (Windows capture
  pending, above).

## NOT RUN / not claimed

- Metrics capture on macOS/iOS/Android release builds and on a
  real Windows machine; Linux host test-build capture (above)
  plus the Windows CI capture step (slice C, claim only once
  green).
- Real-face accuracy, real-device runs, real-time fps.
- Store submission/signing (owner go-ahead).
