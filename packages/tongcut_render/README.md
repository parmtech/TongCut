# tongcut_render

Pure-Dart render layer of TongCut (blueprint slice S7 + integration
slice I2 GPU shader preview). Zero platform dependencies, zero pub
dependencies. FFmpeg *execution* is the platform layer's job; the GPU
shader preview math/uniforms live here so they are headless-testable,
and the Flutter app owns the shader asset + widget.

## What's here

- **Effect-graph IR** (`lib/src/ir.dart`) — one `SourceClip` + ordered
  sealed `EffectNode`s + `RenderCanvas`: `CropNode` (normalized rect),
  `TransformNode` (scale relative to fit-to-canvas / rotation /
  opacity, composited centred over the canvas background),
  `ColourEqNode` (brightness/contrast/saturation), `FilterPresetNode`
  (vivid/warm/cool/mono/faded/dramatic — presets are nothing but named
  colorbalance/curves/hue `ColourParams` scaled by intensity (J1
  LGPL chain), so a preset and the
  equivalent manual EQ compile byte-identically), `TextOverlayNode`
  (S7 **placeholder**: real node/geometry/export via `drawtext`, final
  shaping/rasterization is S9), `AudioNode` (volume + fade-in/out).
  Video nodes apply in list order (sequential semantics). Canonical
  JSON round-trip + stable FNV-1a `graphHash`.
- **Validation** (`lib/src/validation.dart`) — `validateGraph`
  collects *all* errors at once (ranges, duplicate singleton nodes,
  crop overflow, fades longer than the clip, audio node without
  source audio, odd canvas refused rather than silently resized,
  NaN/infinity). Nothing is clamped or dropped. Warnings flag no-op
  nodes, invisible/muted output, and the text-placeholder status.
  Compiling an invalid graph throws `RenderValidationException` with
  the full report.
- **Compiler** (`lib/src/compiler.dart`) — `compileGraph(graph,
  target)` → FFmpeg `-filter_complex` string + `[vout]`/`[aout]`
  labels; `buildExportArgs` → full FFmpeg argument list (list form,
  never a shell string; H.264/AAC only in S7, anything else is an
  honest error, not a silent substitution). Identity colour/preset/
  audio settings emit no filter. Rotate uses even output dimensions
  so centring stays integral and proportional at every target size
  (odd `rotw/roth` measurably shifted the proxy render ~1 px).
  Drawtext escaping verified against system FFmpeg (colon, quote,
  backslash).
- **Preview descriptor** (`lib/src/preview.dart`) —
  `buildPreviewDescriptor(graph, proxyScale)` compiles the *same*
  graph through the *same* compiler at proxy size, and carries
  resolved per-node summaries. It is the FFmpeg proxy preview and
  the fallback for graphs the shader cannot honour.
- **GPU shader preview** (`lib/src/shader_preview.dart`, I2) — one
  fixed Flutter fragment shader (`gpuShaderSource`, shipped in the
  app as `shaders/tongcut_preview.frag`) driven entirely by uniforms
  resolved from the same graph: crop, transform geometry
  (scale/rotate/opacity over background), and up to 8 colour/filter
  stages in graph order (pre-transform stages recolour the clip
  only, post-transform stages the whole canvas — same sequential
  semantics as export). Colour math mirrors the LGPL
  colorbalance/curves/hue chain on
  BT.601 limited-range YCbCr, measured against system FFmpeg raw
  YUV frames. `renderCpuReference` implements the identical math in
  pure Dart for headless golden tests and as the labelled fallback;
  `decideGpuFallback` routes honestly (GPU / CPU / unsupported with
  reasons — never the unfiltered clip). Text overlays, >8 colour
  stages, and crop-after-transform are unsupported in the shader
  and route to the FFmpeg proxy preview with the reason stated.

## Preview = export, by construction

There is one IR and one compiler. Export =
`compileGraph(graph, canvasSize)`; preview =
`compileGraph(graph, canvasSize * proxyScale)`. Same effects, same
order, same parameters, identical `graphHash` and filter sequence;
at `proxyScale: 1.0` the filtergraph strings are byte-identical
(unit-tested). Only dimension-bearing numbers differ.

Measured correspondence on real renders (`tool/parity_check.dart`,
logs in `tool/parity_logs/`, regenerated 2026-12-25, FFmpeg 9.1):
testsrc 640x360 + sine, graph exercising every node, export 640x360
vs preview proxy 0.5 (320x180), t=1.0 s frames, proxy frame upscaled
back — **SSIM All 0.878569** (Y 0.86254), PSNR 23.53 dB, mean abs
diff Y/U/V 5.08/3.33/4.39, plane-mean diffs ≤ 0.65, audio mean
volume −24.2 dB both, self-SSIM sanity 1.0, resampling-only
baseline 0.978086. The residual is proxy-resolution rasterization
(rotation/text) + resampling + encoding on deliberately harsh
testsrc content; deliberately diverged variants measured during
development scored 0.61–0.78. See `tool/parity_logs/PARITY.md`.

## Shader parity (I2, measured)

`tool/shader_parity_check.dart` (logs in `tool/shader_parity_logs/`):
CPU reference (identical math to the shader) vs FFmpeg export
filtergraph, same graph, testsrc2 320x240 — full graph (crop + warm
preset + EQ + transform + post EQ) mean abs diff **6.31/255**, PSNR
19.59 dB; colour-only mean abs diff **1.06/255**, PSNR 39.81 dB;
wrong-preset control 61.16/255 (pre-J1 eq chain). Residuals: LUT rounding, lanczos
vs bilinear resampling under rotation, YUV420 subsampling vs RGB
texture. The app test additionally loads/compiles the fragment
program headless and paints a frame with the expected warm pixel;
platform builds compile the shader asset via impellerc.

## NOT RUN

**Real GPU/device execution is not verified.** No device frame has
been compared against export; `gpuShaderPreviewNotRun` says so
in-band. The platform texture frame source (decoder -> texture) is
still to be wired to import; the widget takes decoded frames today.
Text pixels are likewise not guaranteed identical across hosts
until the S9 text engine lands (validation warns on every text
node), and text graphs route to the FFmpeg proxy preview.

## Run

```sh
dart pub get --offline   # zero deps
dart analyze             # clean
dart test/run_tests.dart # plain runner, exact tally
dart tool/parity_check.dart  # needs system ffmpeg; writes tool/parity_logs/
dart tool/shader_parity_check.dart  # I2; writes tool/shader_parity_logs/
```
