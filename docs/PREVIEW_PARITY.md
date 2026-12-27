# Shader-preview parity

Status: shader carries blur / mask / chroma (no despill) /
range blur+preset / grade vignette+sharpen, measured below;
denoise, chroma despill, grade grain and canvas blur/image
backgrounds preview as a **labelled FFmpeg graph still** (the
identical export graph + mask/chroma/range post filters).
**Real GPU/device execution NOT RUN** — headless shader compile
+ CPU-reference math (identical formulas) vs FFmpeg export is
the evidence here, not a device frame.

## Audit (what was missing)

Before this slice the GPU shader carried colour stages + canvas
geometry only. Per-clip blur and denoise made the graph
shader-unsupported; base-clip mask/chroma and range effects were
not in the preview program at all (layer list + outline only,
labelled export-applied); grade vignette/grain/sharpen went to
the CPU still approximation (sharpness not applied there).
Range adjustments were therefore **not** already in the shader.

## What the shader now carries

One fixed fragment shader (`shaders/tongcut_preview.frag`,
uniforms resolved in `tongcut_render` `buildGpuPreviewProgram`
from the export graph + `ShaderPreviewEffects` — the base
clip's mask/chroma and the active range effect, read from the
identical stored state export compiles):

- **Per-clip blur** (`BlurNode` → export `gblur`): 13×13
  Gaussian taps at step sigma/2 over staged neighbours.
- **Mask shapes** (linear/circle/rect, feather, invert,
  rotation): signed-distance + smoothstep alpha identical to
  `tongcut_colour` `Mask.evaluateAlpha` and the export `geq`
  expression, evaluated in canvas coordinates (base-clip export
  geometry).
- **Chroma key without despill**: alpha from RGB distance
  × 0.45, fitted to FFmpeg `chromakey` alpha on a synthetic
  gradient.
- **Range effects**: preset as a post-transform colour stage;
  blur combined with per-clip blur in quadrature. Export applies
  range effects over the whole composited frame including
  overlay/text layers; preview applies them to the base frame
  (overlay/text drawn above are not range-effected) — labelled
  approximation.
- **Grade vignette + sharpen** when they are the grade's only
  advanced parts: vignette `cos^4(angle · d/corner)` applied in
  limited-range YUV (luma toward 0, chroma toward 128 — an RGB
  multiply measured mean 7.7/255 vs export, the YUV model
  1.8/255); sharpen as luma unsharp against a sigma=1 Gaussian
  (export `unsharp lx=5:la=sharpness/50:ca=0`).

## Measured parity

`packages/tongcut_render/tool/preview_parity_check.dart`
(needs system FFmpeg; exits non-zero over tolerance) measures
the CPU reference — identical math to the shader — against
FFmpeg export filters on a synthetic 320×240 frame (gradient +
shapes + disc, fed as raw RGB to both paths; chroma on a
synthetic green-screen frame). **Stated tolerance for
shader-carried effects: mean abs diff ≤ 4.0/255.** Max diff is
reported, not budgeted (single edge pixels, mostly YUV420
chroma subsampling in the export pipeline, dominate it).

| Case | Mean abs diff /255 | Max | Route |
|---|---|---|---|
| blur sigma 2 | 2.325 | 36 | shader |
| blur sigma 6 | 3.908 | 36 | shader |
| mask circle | 1.252 | 107 | shader |
| mask rect | 1.506 | 109 | shader |
| mask linear | 1.142 | 112 | shader |
| chroma, no despill | 1.504 | 69 | shader |
| vignette 50 | 1.769 | 87 | shader |
| sharpen 50 | 1.639 | 112 | shader |
| vignette 50 + sharpen 50 | 1.776 | 86 | shader |
| range blur sigma 4 | 0.570 | 22 | shader |
| range preset warm | 0.752 | 4 | shader |
| chroma despill model vs export | 2.785 | 108 | FFmpeg graph still |
| grain 50 model vs export | 17.354 | 134 | FFmpeg graph still |

Stress check (same models, testsrc2 through the full export
graph, saturated text edges + YUV420 subsampling): blur
sigma 6 mean 10.8/255, vignette 50 mean 3.4/255 (RGB-multiply
model; YUV model 0.56/255 on that frame), range blur sigma 4
mean 7.9/255. The synthetic-frame tolerance above isolates the
effect math; the testsrc2 numbers are the honest worst case.

Despill stays on the graph still despite a mean under tolerance:
the spill-colour error is concentrated (max 108/255 on the
mixed green block — exactly the pixels despill exists to fix),
so a shader alpha-only key would misrepresent the result.
Grain is temporal FFmpeg `noise`; no still pattern can match it
(mean 17.4/255). Denoise (`nlmeans`) has no shader model within
tolerance. Canvas blur/image backgrounds already rendered as an
exact FFmpeg graph still; a shader approximation would be worse
parity, so that route is kept deliberately.

## Fallback routing (app)

`EditorController` builds the preview program each refresh; a
graph the shader cannot honour and the CPU reference cannot
either (despill, denoise, grain, canvas blur/image, text, …)
renders one frame through `compileGraph` + the
mask/chroma/range post chain (`previewGraphStillPostFilters`,
export order, mask/chroma revealing the canvas background) and
labels it `FFmpeg graph still (preview = export): <reasons>` in
the stage. Advanced colour grades (HSL/curves/LUT/…) stay on
the labelled CPU still. The unfiltered clip is never shown as
preview. A decoder texture is never used while mask/chroma/
range effects are active.

## Decoder texture on iOS/macOS/desktop (feasibility audit)

Not feasible in Dart/Flutter alone, and not faked:

- Flutter fragment shaders sample only `ui.Image`
  (`FragmentShader.setImageSampler`). There is no Dart API to
  sample an external platform texture (Android SurfaceTexture,
  iOS/macOS `CVPixelBuffer`, desktop GL/D3D texture) inside a
  custom fragment shader, on any platform.
- **iOS/macOS identity-graph texture** is feasible only as
  native plugin work: AVPlayer + `AVPlayerItemVideoOutput`
  (`copyPixelBuffer`) feeding a `FlutterTexture`
  (`CVPixelBuffer`) registered with the texture registry, plus
  a method channel mirroring the Android bridge, seek/rotation/
  lifecycle handling, and device proof. Effected graphs would
  additionally need a native Metal compositor running the same
  shader math over the pixel buffer.
- **Desktop (Windows/Linux)** has no standard Flutter decoder
  texture: identity preview would need a native plugin wrapping
  Media Foundation (Windows) or GStreamer/VAAPI (Linux) decode
  into the embedder's external-texture registrar, with
  per-embedder texture-type constraints; effected preview needs
  a native GL/D3D compositor. That is a native-engine slice,
  not a Dart slice.
- Until that native work lands and is device-proven, iOS/macOS/
  desktop keep the labelled FFmpeg-still → shader path (reason
  shown in the stage), and Android keeps decoder texture for
  identity graphs only. Detail: docs/DECODER_TEXTURE_PREVIEW.md.

## NOT RUN

- Real GPU/device shader execution and frame-vs-export parity
  on hardware (all platforms), preview fps/thermal.
- Real green-screen footage chroma/despill quality; real-footage
  blur/mask quality.
- iOS/macOS/desktop decoder texture; native GL/Metal compositor
  for effected live preview.
