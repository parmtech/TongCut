# tongcut_motion (TongCut S11)

Pure-Dart motion layer for TongCut. Zero dependencies, offline-buildable.
Local only in S11 — not pushed to GitHub.

## What's here

- **Speed curves** (`SpeedCurve`): control points over normalised source
  position (speed 0.1x–100x), linear or smooth (smoothstep, no overshoot)
  interpolation, `speedAt` / `speedAtSourceTime` / `speedAtTimelineTime`,
  and exact source↔timeline mapping by integration —
  `timelineDuration`, `sourceToTimeline` (adaptive Simpson of
  `∫ ds/speed(s)`, split at control points), `timelineToSource`
  (bisection inverse; mapping is strictly increasing since speed > 0).
  Immutable point editing, JSON round-trip, 8 own presets (Normal,
  Gentle/Deep Slow, Fast Forward, Ramp Up/Down, Hero Middle, Pulse).
  Curve is a function of *source* position: slow sections stretch on the
  timeline, fast sections compress.
- **Keyframe graph helpers** (`CubicBezierEasing`, `KeyframeTrack`,
  `TransformKeyframeTracks`): CSS-style cubic-bezier easing with a
  Newton+bisection solver (always converges for valid curves), velocity
  via `derivative`, overshoot curves (easeOutBack etc.), 10 named easing
  presets. Tracks hold/linear/bezier segments, clamp outside the keyed
  range, expose `segmentIndexAt`, `evaluateDerivative` and graph
  `sample`s; bundled transform tracks evaluate to a `TransformState`
  (normalised offset, scale, rotation, opacity, blur) with renderable
  clamping. JSON round-trip throughout.
- **Transitions library** (`transitionPresets`, 17 own presets):
  fade (incl. dip-to-black/white), dissolve, slide ×4, wipe ×4,
  zoom in/out, blur dissolve, spin ×2 — each with duration, direction,
  softness, intensity, easing and audio-crossfade parameters, validated
  per kind. `progressAt` gives the eased progress for the GPU preview.
- **FFmpeg builder** (`buildXfadeFilter`, `buildAcrossfadeFilter`,
  `planTransitionChain`): xfade/acrossfade filter-graph strings with
  chained offsets for N clips (total = Σclips − Σtransitions).
  Honest fidelity: xfade has no spin and no zoom-out — those throw
  `UnsupportedError` unless `allowFallback: true`, which substitutes
  dissolve/fade *with a warning*. Softness/intensity/custom easing are
  preview-only and reported as plan warnings, never silently dropped.
  Audio-crossfade-off joints use `concat` with a drift warning.
- **Animation presets** (`animationPresets`, 22 own presets):
  in (fade/slide×4/zoom/spin/pop/bounce/blur), out (fade/slide×4/zoom/
  spin/blur), combo whole-clip (fade-zoom, pulse, drift, wiggle).
  `evaluate(time, clipDuration)` → `TransformState`; over-long in/out
  windows clamp to the clip; `evaluateInOut` composes overlapping
  in+out (offsets/rotation add, scale/opacity multiply).

## NOT RUN / not in S11

- **Optical flow smooth slow motion is S14** — not implemented or tested
  here. Deep-slow presets will look steppy until S14 lands.
- No GPU preview rendering, no variable-speed FFmpeg export graph
  (setpts/atempo for speed curves), no device testing. This package is
  the model + maths + filter-string layer only.
- Spin / zoom-out transitions have no FFmpeg xfade equivalent (verified
  against ffmpeg 9.1 `xfade` options); export fallback is explicit.

## Verify

```sh
dart pub get --offline
dart analyze
dart run test/run_tests.dart   # plain runner, exact tally printed
dart run tool/ffmpeg_smoke.dart  # real xfade encode + ffprobe + pixels
```

The smoke joins red/blue lavfi colour clips (2s each) with the builder's
own graph (0.5s fade + acrossfade), probes the MP4 (~3.5s, 320×240
H.264/AAC) and checks extracted frame colours before/during/after the
transition. Artefacts: `build/xfade-smoke.mp4`, `build/ffmpeg-smoke.log`.
