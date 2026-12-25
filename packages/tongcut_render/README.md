# tongcut_render

Pure-Dart render layer of TongCut (blueprint slice S7). Zero platform
dependencies, zero pub dependencies. FFmpeg *execution* and the GPU
shader preview are the platform layer's job; this package is the
testable effect-graph/compiler logic around them.

## What's here

- **Effect-graph IR** (`lib/src/ir.dart`) — one `SourceClip` + ordered
  sealed `EffectNode`s + `RenderCanvas`: `CropNode` (normalized rect),
  `TransformNode` (scale relative to fit-to-canvas / rotation /
  opacity, composited centred over the canvas background),
  `ColourEqNode` (brightness/contrast/saturation), `FilterPresetNode`
  (vivid/warm/cool/mono/faded/dramatic — presets are nothing but named
  eq+hue `ColourParams` scaled by intensity, so a preset and the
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
  resolved per-node summaries for the platform GPU layer.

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

## NOT RUN

**GPU shader preview is not implemented or verified here.** It is
platform-layer work; `gpuShaderPreviewNotRun` in the descriptor says
so in-band. The platform layer must consume the descriptor's node
summaries and pass its own parity test against this reference before
anyone claims GPU preview = export. Text pixels are likewise not
guaranteed identical across hosts until the S9 text engine lands
(validation warns on every text node).

## Run

```sh
dart pub get --offline   # zero deps
dart analyze             # clean
dart test/run_tests.dart # plain runner, exact tally
dart tool/parity_check.dart  # needs system ffmpeg; writes tool/parity_logs/
```
