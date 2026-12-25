# tongcut_beauty (S15 + S16)

Pure-Dart, zero-dependency model layer for TongCut beauty, templates and
photo mode. No GitHub/platform code here; this package is the testable
contract the platform layer implements against.

## Scope

- **Beauty parameters** (`beauty_params.dart`): skin smooth, blemish
  removal, dark-circle reduction, teeth whitening, eye brightening;
  face reshape (slim, jaw, cheek, forehead, chin, nose, lips, eyes);
  body reshape (slim, waist, shoulders, hips, leg length, head size);
  makeup (lipstick, blush, eyeshadow, eyeliner, brows, lashes, contact
  lenses) with colour/style choices; hair colour; portrait light.
  Every strength is 0–100, validated, JSON-round-trippable, lerp-able.
- **Own presets** (`presets.dart`): Original, Bare Glow, Matte Lemon
  Fresh, Studio Portrait, Festival Colour, Soft Matte. Original names
  and values; no third-party preset material.
- **Face landmarks** (`landmarks.dart`): 468-point abstraction —
  `FaceLandmarkSet`, semantic regions/anchors via `LandmarkTopology`,
  `FaceLandmarkProvider` interface. **No model is bundled or chosen.**
- **Shader uniforms** (`shader_uniforms.dart`): uniform naming, pass
  order/skipping, std140 block layout, landmark data-texture design
  (468×1 RGBA float). Design only — no shader code.
- **Before/after** (`before_after.dart`): edited / hold-original /
  split-view state feeding `uBeforeAfterMix`.
- **Privacy** (`privacy.dart`): on-device-only guarantee, structural —
  zero deps, no network types in `lib/` (test-scanned), landmarks
  ephemeral and never serialised, frames never enter this layer.
- **Templates** (`templates.dart`): save project as template (user
  media → placeholders with timing/constraints, text → editable slots),
  per-asset `AssetLicence` records, publishability checks (missing /
  non-commercial / no-redistribution licences block), attribution list,
  instantiate with all-problems-at-once reporting.
- **Photo mode** (`photo_mode.dart`): aspect crop math with focus
  clamping, filter choice, beauty reuse, text/sticker overlays,
  rotation/flip, output-size math, collage layout math (grid/row/
  column/hero-left, 1–9 photos, gap/padding, non-overlapping).

## NOT RUN / not in this package

- Real face detection / landmark inference — no model bundled.
  **Decision needed:** choose a permissively licensed (Apache-2.0/MIT
  class) 468-point landmark model whose *weights* licence also allows
  commercial redistribution inside the app, verify both licences, then
  fill `LandmarkTopology` from its documented topology.
  `landmarkModelRequirement` records these constraints in code.
- GPU shaders implementing the uniform contract.
- Device real-time performance proof (preview fps, thermals).
- Hair segmentation, body-pose estimation (body reshape will need its
  own on-device model decision, same licence bar).

## Verify

```sh
~/workspace/tools/dart-sdk/bin/dart pub get --offline
~/workspace/tools/dart-sdk/bin/dart analyze
~/workspace/tools/dart-sdk/bin/dart test/run_tests.dart
```
