# TongCut — Beauty Pipeline (I4 wiring + K3 UI)

Deterministic landmark/shader beauty. **No AI generation, no cloud, no
model bundled.** AI features remain skipped with hooks only (blueprint
§2); beauty is classic geometry + masked blending, on-device.

## What is wired now

`packages/tongcut_beauty/lib/src/pipeline.dart`:

- **Synthetic fixture face** — parametric 468-point face +
  `syntheticTopology()` + seeded synthetic portrait image. For tests
  and preview plumbing only; it detects nothing and its indices must
  never be used with a real model.
- **`BeautyPipeline.plan(settings, face:)`** — settings + landmarks →
  ordered passes, shader uniforms (contract from `shader_uniforms.dart`),
  std140 block size, 468×1 landmark texture data. Fails closed: no face
  or confidence < 0.5 drops reshape/skin/detail/makeup passes with a
  human-readable note; portrait light + composite may still run.
- **`BeautyPipeline.applyCpu(...)`** — CPU reference render on RGBA
  bytes: face/jaw/cheek slim warp (inverse-mapped, bilinear), skin
  smooth/blemish (edge-guarded blur blend inside face mask), dark-circle
  lift, teeth whitening, eye brightening, lipstick/blush/eyeshadow/hair
  tints, radial portrait light, before/after mix. Alpha untouched,
  corners untouched, identity/mix-0 returns the original bytes.
- **GLSL ES 3.00 sources** — vertex + fragment shaders generated from
  the uniform contract so names cannot drift; warp constants match the
  CPU reference (asserted by test). Makeup/hair region passes read
  `uLandmarks` in the platform layer.
- **`LandmarkSmoother`** — temporal EMA for video jitter, resets on
  tracking-id change or confidence collapse.
- **`SyntheticLandmarkProvider`** — `FaceLandmarkProvider` returning
  the fixture, so UI/preview wiring can be built and tested today.

## Editor UI wiring (K3)

The Beauty tool in the editor opens `BeautyPanel`
(`apps/tongcut/lib/beauty/`): own presets, per-category strength
sliders (all 28 parameters), makeup/hair colour swatches (own
palette), before/after hold-original + split divider, and a
CPU-reference preview (`BeautyPipeline.applyCpu` on the synthetic
fixture face, BMP-encoded synchronously per slider tick).

Honest scope, stated in the panel: **no landmark model is bundled
yet**, so the preview is labelled synthetic — it is not the user's
clip — and beauty is **not applied in export**. Settings commit
per clip as one undoable command, stored JSON-safe in clip
properties (`beauty` key, round-trips the project format), so they
apply unchanged once a model is approved. The export planner warns
per clip that beauty is saved but not applied; nothing is silently
dropped. Body-reshape sliders save values but the CPU reference
does not apply them (needs a body-landmark model) — the panel says
so when they are active. (Superseded by slice I: body reshape
renders via classic-CV segmentation, no body model — see
`docs/BODY_SEGMENTATION_RESHAPE.md`.)

Model decision: `docs/BEAUTY_MODEL_LICENCES.md` evaluates
code+weights licences; MediaPipe Face Landmarker (Apache-2.0 code
and weights, 478 points, official Flutter package for all five
platforms) is recommended, pending owner approval. dlib 68-point
and InsightFace weights are non-commercial; face-api.js and OpenCV
LBF weights licences are unclear — none of those may be bundled.

## Landmark adapter (L3)

`packages/tongcut_beauty/lib/src/mediapipe_adapter.dart` wires the
recommended MediaPipe Face Landmarker (478 points) into this pipeline
without bundling it: licence record, fail-closed gate (owner approval
/ bundling / SHA-256 / notices / platform floors), documented topology
(image-left), strict raw validation and 478->468 conversion with iris
centres retained, and a provider over an injected platform detector
callback. The synthetic 478-point fixture proves adapter -> topology
-> CPU retouch/reshape/makeup; it detects nothing. Exact blocker and
bundling checklist: `docs/BEAUTY_MODEL_LICENCES.md` (L3 status).

## Tests (synthetic faces/fixtures)

`packages/tongcut_beauty/test/run_pipeline_tests.dart` — 128 checks:
fixture geometry/symmetry/determinism, provider + smoother behaviour,
plan pass ordering and fail-closed gating, landmark texture shape,
identity/mix invariants, skin-variance reduction, warp locality,
lipstick/blush/portrait/teeth/eye effects, no-face and low-confidence
renders, shader uniform contract and brace balance. Existing S15/S16
suite (189 checks) still passes, including the structural no-network
scan of `lib/`.

## NOT RUN / not claimed

- Real face detection / landmark inference — **no model chosen**
  for bundling yet and none bundled (MediaPipe is only recommended,
  pending owner approval).
  K3 licence evaluation (`docs/BEAUTY_MODEL_LICENCES.md`)
  recommends MediaPipe Face Landmarker (Apache-2.0 code+weights,
  478 points); L3 landed the fail-closed adapter + documented
  topology + synthetic proof. Owner approval still needed for
  bundling, Android API 28+ / macOS 14+ Apple-Silicon beauty
  floors, notices and store privacy wording; topology verification
  against live model output is NOT RUN.
- GPU shader compile/run on any device — shader text is
  contract-tested only. Preview=export parity for beauty: NOT RUN.
- Real-time performance (fps/thermals) on any phone: NOT RUN
  (see `docs/DEVICE_MATRIX.md`).
- Body reshape, hair segmentation, lashes/lenses/brows detail: model
  parameters exist; CPU reference no-ops them, platform passes pending.
  Not faked in UI copy. (Body reshape superseded by slice I classic
  segmentation; hair/lashes/lenses/brows still pending.)
- Makeup assets are colour tints only — no third-party assets, nothing
  from any other editor.

## Slice G accuracy hardening (synthetic proof only)

- **Anchor-geometry plausibility**
  (`beautyFaceGeometryProblem` in `frame_quality.dart`):
  selection under the MediaPipe topology rejects mirrored
  eyes/mouth, eye/nose/chin disorder, implausible inter-eye
  ratio and non-face box aspect, counted + labelled like
  other skips. Bounds are conservative (profile/tilted
  faces pass).
- **Lighting judged on the largest selected face**, not the
  detector's first listing.
- **Low-light / overexposed adaptive strength**
  (`beautyLightingStrengthScale`): makeup/reshape/hair
  strengths scale down (low light 0.45-0.80 by mean luma,
  overexposed 0.70), labelled in result notes with
  `strengthScale` recorded; skin smoothing and portrait
  light keep full strength.
- **Temporal landmark smoothing**
  (`BeautyTemporalSmoother`): centre-matched EMA across
  frames in video export pre-render; scene cuts and new
  faces pass through unsmoothed. Preview (single frame) is
  unsmoothed; settings/passes identical.
- **Harness**: `integration_test/beauty_fps_test.dart` adds
  multi-face (4) CPU, low-light CPU and detector
  blank/low-light lines (synthetic fixture; faces=0 on a
  drawing is honest, not a failure). Package proof:
  `packages/tongcut_beauty/test/run_slice_g_tests.dart`.
- **Metrics capture CI**:
  `.github/workflows/beauty-metrics-capture.yml` (Android
  release manifest + AOSP emulator packet capture, macOS
  release entitlements + tcpdump capture, pcap checker
  `tools/beauty_metrics_pcap_check.py` self-tested). Until
  that workflow runs green, macOS/Android release capture
  remains NOT RUN — see docs/BEAUTY_METRICS_CAPTURE.md.

NOT RUN: real-face accuracy, real-device fps/thermals, GPU
shader on a physical device.

## Slice I: body segmentation / cutouts / body reshape

Classic-CV segmentation (no model), mask-driven cutout
presets in export pre-render, and body reshape rendered in
the shared frame path. Method, limits, synthetic IoU proof
and per-row remaining gaps: `docs/BODY_SEGMENTATION_RESHAPE.md`.
Real-face/real-footage/device NOT RUN.
