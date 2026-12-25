# tongcut_colour (S12 + S13)

Pure-Dart, zero-dependency colour layer for TongCut. Models + FFmpeg
filter-argument builders only — no GPU preview code, no device code.

## Scope

**S12 colour**
- `ColourAdjustment` — brightness / contrast / saturation / exposure /
  highlights / shadows / temperature / tint / sharpness / vignette /
  grain / fade (sliders -100..100, grain/fade 0..100) →
  `colorbalance`+`curves`+`hue` (LGPL chain, J1),
  `exposure`, `colortemperature`, `colorbalance`, master `curves`
  (highlights/shadows/fade composed into one curve), `unsharp`,
  `vignette`, `noise`. Identity sliders emit nothing.
- `HslAdjustments` — 6 hue bands × hue/saturation/lightness →
  `huesaturation` per band, plus a pure-Dart reference
  (`applyToRgb`, triangular falloff) and RGB↔HSL conversion.
- `ToneCurve` / `CurveSet` — master + R/G/B curves, monotone-cubic
  (PCHIP) reference interpolation → `curves=...:interp=pchip`.
- `ColourWheels` — lift/gamma/gain wheels + luminance →
  `colorbalance` shadows/midtones/highlights.
- `CubeLut` — `.cube` 3D LUT parser + validator (TITLE, LUT_3D_SIZE,
  DOMAIN_MIN/MAX, legacy LUT_3D_INPUT_RANGE; honest line-numbered
  errors, 1D LUTs rejected, out-of-range values warned) → `lut3d`
  args, trilinear reference sampler, intensity via split/blend graph.
- `AdjustmentLayer` / `AdjustmentStack` — timed, enabled, opacity,
  all tools + LUT + optional mask → timeline-gated
  (`enable='between(t,...)'`) filter plan with explicit warnings.

**S13 masks / key / blend / PiP**
- `Mask` — `LinearMask`, `CircleMask` (ellipse, rotation), `RectMask`
  (rounded corners, rotation), feather + invert → `geq` alpha
  expression implementing the same smoothstep as the Dart reference
  `evaluateAlpha`.
- `ChromaKey` — key colour, similarity, blend, spill (auto green/blue
  detection) → `format=yuva420p,chromakey,despill`. Spill requested
  with a non-green/blue key throws instead of silently dropping it.
- `BlendMode` — 30 editor modes → `blend` c0–c2 mode + alpha normal +
  opacity. HSL component modes (hue/saturation/colour/luminosity)
  have no FFmpeg equivalent and throw `UnsupportedError`.
- `PipTransform` — normalised position/size, corner presets, rotation,
  opacity, corner radius (geq), flips → scale/overlay graph fragment.

All models validate ranges, support JSON round-trip and value equality.

## Approximations (honest list)

FFmpeg export approximates the editor/GPU-preview model; it is not
bit-identical. Per-file doc comments detail each one. Headlines:
`huesaturation` band boundaries are fixed; `colorbalance` bands are
not true lift/gamma/gain; adjustment-layer opacity scales sliders
toward identity instead of alpha-blending a graded copy; `lut3d` has
no timeline `enable`, so a timed LUT layer warns and applies
clip-wide unless the export is segmented; masked adjustment layers
need a split/blend graph (plan warns, plain chain is unmasked);
`geq` masks are correct but slow (CPU per-pixel); blend operates
per-component in the stream format (convert to `gbrp` for RGB);
rotated PiP pivots on its expanded bounding box.

## NOT RUN

GPU preview parity per tool (adjustment, HSL, curves, wheels, LUT,
adjustment layers, masks, chroma key, blend modes, PiP) — **NOT RUN**,
needs a device with the preview shaders. Nothing here claims preview
and export match; the Dart reference functions (curves PCHIP, HSL
falloff, mask alpha, LUT trilinear) are the model a shader should be
checked against.

## Verify

```sh
dart pub get --offline
dart analyze
dart run test/run_tests.dart        # plain runner, no package:test
bash tool/ffmpeg_smoke.sh           # real ffmpeg, package-generated chains
```

Smoke (ffmpeg 9.1, lavfi sources, outputs in `../../smoke/`):
grade chain (exposure+colorbalance+curves+hue+colortemperature+
unsharp+vignette+noise+huesaturation+curves+colorbalance) on
`testsrc2` with a green-screen `chromakey`+`despill` foreground
composited over it; feathered circle mask (`geq`); `lut3d` with the
identity fixture; `blend` multiply; PiP overlay. All outputs probed
with ffprobe (320×180, 10 frames, 1.0 s) and frames eyeballed.
