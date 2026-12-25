# tongcut_track (S14)

Pure-Dart, zero-dependency stabilization / motion-tracking /
optical-flow slow-motion layer for TongCut. Model + maths + FFmpeg
filter-string builders only: no CV, no rendering, no GPU code.
Platform layers supply motion estimation / tracking and preview.

## Stabilization — own transform-based design (vidstab excluded)

FFmpeg's `vidstabdetect`/`vidstabtransform` wrap **libvidstab
(GPL)** and must not ship in TongCut. No builder here ever emits a
vidstab filter (pinned by tests). Two supported routes:

1. **Own two-pass (primary).** Pass 1 is the platform layer behind
   `InterFrameMotionEstimator` (feature detection + matching +
   RANSAC similarity fit; OpenCV is Apache-2.0, GPL trackers are
   not allowed) producing per-frame `FrameMotion` deltas.
   Pass 2 (`planStabilization`) integrates the camera path, smooths
   it over `StabilizationSettings.smoothingWindow` (Gaussian or
   moving-average kernel), derives per-frame corrections
   (`strength · (smoothed − actual)`, translation + optional
   rotation/scale), and computes crop/zoom compensation:
   `requiredZoom` from the largest border any correction would
   expose, capped by `maxZoom` with an explicit residual-border
   warning instead of silent over-zoom. Renders via GPU preview or
   `StabilizationPlan.ffmpegFilterChain()` (per-frame
   rotate + crop-window expressions → scale).
2. **`deshake` fallback** (`DeshakeSettings`): single-pass core
   libavfilter (LGPL) block matching. Translation only, lags, edge
   fill instead of crop/zoom — warnings in
   `DeshakeSettings.warnings` must reach the UI.

## Motion tracking model

`MotionTrack`: timestamped `TrackSample`s (normalized position,
scale, rotation, confidence, source), linear / Catmull-Rom / hold
interpolation, clamped+flagged extrapolation, low-confidence span
detection, smoothing that preserves manual anchors, and
`MotionTrack.fromPointPair` for 2-point scale/rotation.
Manual correction is stored as `CorrectionKeyframe` offsets on top
of the automatic track (`withManualPosition` for drag gestures), so
re-tracking does not destroy user fixes; `bakeCorrections()` for
export. `attachedLayerPlacement()` turns a pose + `AttachSettings`
(offset, follow scale/rotation) into a pixel-space layer placement,
passing track confidence through so the UI can flag unreliable
attachment.

## Optical-flow slow motion (`minterpolate`)

`OpticalFlowSettings` (quality/balanced/fast presets) builds
frame-rate-conversion and slow-motion chains
(`tpad clone-pad → setpts → minterpolate → trim`). The pad/trim
wrapper fixes measured minterpolate tail truncation (bare filter:
113 frames/1.883 s for 2 s 15→60 fps; wrapped: exactly
120/2.000 s). `estimateSlowMotionCost()` gives synthesized-frame /
megapixel-frame / relative-cost tiers for render-queue UX.
Honest warnings (`OpticalFlowSettings.warnings`): synthesized
frames are not high-fps capture; occlusion/fast/non-rigid motion
warps and ghosts; quality falls off beyond ~4× from 30 fps; it is
many-times-realtime on phone CPUs. Audio pairs with `atempo`
separately.

## Reverse / freeze

`ReverseSettings`: `reverse`/`areverse` graph with configurable
input indices, raw-memory estimate (reverse buffers the whole
segment), and an output-ordered `chunkPlan` bounded by duration
and/or memory budget. `FreezeSettings`: mid-clip freeze-hold via
split/trim/loop/concat graph (audio must be delayed separately —
documented), two-input `freezeframes` range replacement, and
`tpad` clone holds at clip edges.

## Verification

- `dart pub get --offline`, `dart analyze` — clean (strict casts/
  inference/raw-types).
- `dart run test/run_tests.dart` — 26 tests, 287 assertions, PASS
  (plain runner, no package:test).
- `dart run tool/ffmpeg_smoke.dart` — real FFmpeg 9.1 on synthetic
  shaky testsrc2 (sinusoidal crop wander): deshake 60 frames/2.000 s,
  own-plan chain 60/2.000 s (requiredZoom 1.0696, crop 298×224 from
  320×240), minterpolate 15→60 fps exactly 120/2.000 s, 2× slow-mo
  60/2.000 s, reverse 30/1.000 s, freeze 90/3.000 s. Log in
  `build/smoke.log`, outputs in `build/*.mp4`.

## NOT RUN / not claimed

Real CV motion estimation, stabilization quality, and tracking
accuracy on device footage; optical-flow artifact quality on real
motion; on-device render performance. Those need the platform
tracker/estimator and device footage. Synthetic-path maths and
filter-string correctness are what is verified here.
