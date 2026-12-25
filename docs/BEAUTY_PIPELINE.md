# TongCut — Beauty Pipeline (I4 wiring)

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

- Real face detection / landmark inference — **no model chosen**.
  Decision still needed: permissively licensed (Apache-2.0/MIT class)
  468-point model whose *weights* licence allows commercial
  redistribution in-app; then fill `LandmarkTopology` from its
  documented topology and implement the provider per platform.
- GPU shader compile/run on any device — shader text is
  contract-tested only. Preview=export parity for beauty: NOT RUN.
- Real-time performance (fps/thermals) on any phone: NOT RUN
  (see `docs/DEVICE_MATRIX.md`).
- Body reshape, hair segmentation, lashes/lenses/brows detail: model
  parameters exist; CPU reference no-ops them, platform passes pending.
  Not faked in UI copy.
- Makeup assets are colour tints only — no third-party assets, nothing
  from any other editor.
