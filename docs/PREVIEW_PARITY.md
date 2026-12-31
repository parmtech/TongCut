# Shader-preview parity

Status (preview parity I, 2026-12-29; slice A partial-close,
2027-01-01): the live shader now carries the full colour grade
(HSL exact `huesaturation` model / curves / wheels / LUT baked
into a lattice texture), grain (amplitude re-measured, stats
budgeted), green/blue despill incl. expand (exact point
formulas), bilateral denoise refit (labelled `nlmeans`
approximation), canvas blur/image backgrounds, and — via a
second whole-frame shader pass (Impeller
`ImageFilter.shader`) — range effects and adjustment layers
over the composited stage including overlay/text, as export
applies them over the whole frame. Shaped xfade transitions
preview with measured alpha geometry for every pack primitive
(dissolve hash exact; slice/distance/pixelize/hblur/
fadegrays labelled approximations). Effected preview remains
still-based; a byte-bounded LRU still cache removes redundant
FFmpeg extraction on slider edits/playhead revisits.
**Real GPU/device execution NOT RUN** — headless shader compile
+ pixel renders, CPU-reference math (identical formulas) vs
FFmpeg export, and synthetic frames are the evidence here, not
a device frame. Impeller whole-frame execution on device is
likewise NOT RUN.

## What the shaders carry

Base shader (`shaders/tongcut_preview.frag`, 138 uniform
floats, samplers 0 source / 1 pre grade LUT / 2 post grade LUT
/ 3 canvas background image; sampler names carry their index
because impellerc assigns sampler indices alphabetically).
Uniforms are resolved in `tongcut_render`
`buildGpuPreviewProgram` from the export graph +
`ShaderPreviewEffects`, the identical stored state export
compiles:

- **Live grade via baked LUT textures.** Point-operation stage
  groups (adjustment incl. exposure/temperature/tint/
  highlights/shadows/fade, HSL, curves, wheels, `.cube` LUT,
  filter presets, adjustment layers with opacity mix) compose
  in Dart in export order and bake into a 33³ lattice strip
  texture (1089×33; hardware bilinear in R/G, manual mix across
  blue slices). Two groups: pre-transform clip stages and
  post-transform range/adjustment stages. Basic-only groups
  keep the exact stage uniforms; a group bakes when it has an
  advanced point grade, an adjustment layer, or >8 stages.
  Multiple different `.cube` LUTs are supported (clip LUT in
  the pre group, adjustment LUT in the post group); missing
  parsed LUT data refuses preview instead of showing ungraded.
  Bake error on an extreme combined grade: mean 0.461/255,
  max 17.8/255 at a saturation-clipping kink (33³, measured
  2026-12-29; 17³ measured mean 1.050, 49³ mean 0.345).
  Temperature uses exact `colortemperature` Planckian gains
  (measured <0.004 gain error at 3000–10000 K); wheels/tint use
  a `colorbalance` model fitted to FFmpeg (band weights by
  lightness, 0.698× throw, preserve-lightness restore;
  wheels case mean 9.67 → 1.26/255, temperature 25 mean
  9.71 → 1.56/255 after fitting). HSL is the exact FFmpeg
  `huesaturation` point model (slice A: triangular band weight
  × RGB chroma blending toward a grey-axis hue rotation with
  saturation/intensity scaling, bands sequential r/y/g/c/b/m;
  300-colour grid mean ≤0.05/255 per band, extreme six-band
  mean 0.26/255 in RGB; parity-frame extreme six-band
  1.575/255 budgeted). The extreme combined grade still
  measures ~25/255, and the breakdown case proves that diff
  is the non-HSL components (exposure/temperature/highlights/
  shadows/fade/curves/wheels composition + YUV conversion),
  not HSL: combined-without-HSL 25.824, HSL bands alone
  1.398/255. Recorded, not budgeted, not claimed closed.
- **Grain**: per-channel uniform hash noise at the measured
  export amplitude. Slice A re-measurement corrected the
  amplitude: `noise=alls=30` through the export chain gives
  aggregate std ~17/255 (per-channel 17.1/12.7/20.3, YUV-plane
  noise converted to RGB), i.e. uniform amplitude alls/255
  (grain 50 → ±30/255), not the earlier alls/2. Parity tool
  budgets aggregate std delta (0.158/255 measured, budget
  1.5); mean delta 2.474/255 is the export YUV limited-range
  conversion bias (constant ~-2 at alls 12/30/60), recorded.
  Pattern is a different temporal sample (diff mean
  19.819/255 at grain 50, recorded). Integer-hash grain
  identical to the CPU reference was tried and impellerc's
  SkSL backend crashes/invalidates on uint/bitwise ops, so
  the shader keeps the sin hash.
- **Despill (green/blue, incl. expand)**: exact point formulas
  reverse-measured vs FFmpeg 9.1 (despill only ever lowers
  green): green `g' = min(g, mix*r + (1-mix)*(1-expand)*b)`;
  blue `g' = clamp(min(g, mix*r + ((2-mix) -
  expand*(1-mix))*g - b), 0, 1)`. 400-colour grid mean
  ≤0.14/255, max 1/255; through the chromakey+despill export
  chain on synthetic screens: green 1.223, green+expand
  1.182, blue 1.119, blue+expand 1.097/255, all budgeted.
  Only an unresolved spill type (key neither green- nor
  blue-dominant under auto, or type none with spill > 0)
  stays on the labelled graph still.
- **Denoise**: 9×9 bilateral approximation of `nlmeans`
  (spatial sigma 3 texels, refit blend/range-sigma mapping,
  slice A grid search on two synthetic noisy frames; patch-NLM
  variants measured, not better overall). Parity frame
  s6/s10/s20: 2.097/2.222/2.979/255 (was 3.373/2.845/3.894);
  second noisier frame ~5.2/5.6/9.3/255 — over tolerance on
  noisier content, labelled an approximation in the UI.
  Skipped while clip/range blur is active, CPU mirrors.
- **Canvas backgrounds**: blur = cover fill from the source
  frame, 13×13 Gaussian, dim; image = cover sample of the
  decoded background image, dim. A missing background image
  refuses to the labelled graph still. Canvas transform +
  transform/motion node stays on the graph still.
- **Blur / mask / chroma key / vignette / sharpen** as before
  (13×13 Gaussian, mask SDF, chroma alpha × 0.45, `cos^4`
  vignette in limited-range YUV, luma unsharp).

Whole-frame shader (`shaders/tongcut_wholeframe.frag`, 14
uniform floats; sampler 0 engine stage image, 1 baked post
LUT) runs through `ui.ImageFilter.shader` + `ImageFiltered`
over base + transition + overlay/text widgets (labels,
outlines and controls stay outside). It carries range denoise
(bilateral), range blur, post sharpen, the baked post grade
(range preset + adjustment layers incl. opacity), post
vignette and post grain. Impeller only: where
`ImageFilter.isShaderFilterSupported` is false, the post group
applies over the base frame only and the stage labels it
("Range/adjustment preview over base frame only on this
backend; export applies over whole frame incl. overlay/text").
Post sharpness without the whole-frame pass routes to the
labelled graph still. Preview order is range preset then
adjustment layers; export is strict track order — stacking
them the other way round is a labelled approximation.

Shaped transitions: the stage renders a generated alpha/
overlay mask from the measured xfade model
(`tongcut_motion` `xfadePreviewAt`, slice A) for every pack
primitive: cosine-window soft shapes (circle/vert/horz/
smooth/diag/radial), exact dissolve hash
(`fract(sin(x*12.9898+y*78.233)*43758.5453)` in float32,
thresholds matched to ~0.004), fadeblack/white measured
fast-out/slow-in coefficients via colour overlay (not
half-and-half), crop-to-black phases, squeeze bands
(squeezeh = top/bottom, measured — the old preview had side
bands, which is squeezev), zoomin second-half, slide/wipe
edges. `packages/tongcut_motion/tool/xfade_parity_check.dart`
measures model vs FFmpeg xfade alpha (64×48, yuv420p,
p=0.25/0.5/0.75, both directions): alpha-modelled primitives
mean ≤6.286/255 (diag worst after corner-distance fit), budget 20/255. Labelled
approximations: slice strip offsets (mean ~25–32 recorded),
distance (colour-distance dependent, mid distance assumed),
pixelize block sampling, hblur sigma, fadegrays
desaturation, outgoing squeeze/zoom re-sampling.

## Measured parity

`packages/tongcut_render/tool/preview_parity_check.dart`
(needs system FFmpeg; exits non-zero over tolerance) measures
the CPU reference — identical math to the shaders — against
FFmpeg export filters on a synthetic 320×240 frame (gradient +
shapes + disc, fed as raw RGB to both paths; chroma on a
synthetic green/blue-screen frames, denoise on a
deterministically noised copy). **Stated tolerance for
shader-carried effects: mean abs diff ≤ 4.0/255.** Max diff is
reported, not budgeted (single edge pixels, mostly YUV420
chroma subsampling in the export pipeline, dominate it).
Run 2027-01-01 (slice A): RESULT PASS.

| Case | Mean abs diff /255 | Max | Route |
|---|---|---|---|
| blur sigma 2 | 2.325 | 36 | shader |
| blur sigma 6 | 3.908 | 36 | shader |
| mask circle | 1.252 | 107 | shader |
| mask rect | 1.506 | 109 | shader |
| mask linear | 1.142 | 112 | shader |
| chroma, no despill | 1.504 | 69 | shader |
| chroma, green despill | 1.223 | 54 | shader |
| chroma, green despill + expand | 1.182 | 53 | shader |
| chroma, blue despill | 1.119 | 40 | shader |
| chroma, blue despill + expand | 1.097 | 40 | shader |
| vignette 50 | 1.769 | 87 | shader |
| sharpen 50 | 1.639 | 112 | shader |
| vignette 50 + sharpen 50 | 1.776 | 86 | shader |
| range blur sigma 4 | 0.570 | 22 | shader |
| range preset warm | 0.752 | 4 | shader |
| LUT grade baked | 1.553 | 111 | shader |
| denoise bilateral s=6 | 2.097 | 112 | shader (labelled approx) |
| denoise bilateral s=10 | 2.222 | 87 | shader (labelled approx) |
| denoise bilateral s=20 | 2.979 | 80 | shader (labelled approx) |
| canvas blur background | 1.867 | 104 | shader |
| whole-frame range preset + adjustment (opacity 0.7) over overlay block | 1.145 | 7 | whole-frame shader |
| grain 50 pattern diff | 19.819 | 158 | shader grain (pattern differs, recorded) |
| grain 50 stats | std delta 0.158 | mean delta 2.474 | shader grain (std budgeted 1.5; mean = YUV bias) |
| HSL extreme six-band | 1.575 | 57 | shader (exact huesaturation model) |
| HSL moderate bands | 1.398 | 110 | shader |
| advanced grade without HSL | 25.824 | 114 | shader (breakdown, recorded) |
| extreme combined grade incl. HSL | 25.015 | 114 | shader (non-HSL diff, recorded) |

Stress check from the earlier slice (same blur/vignette/range
models, testsrc2 through the full export graph, saturated text
edges + YUV420 subsampling): blur sigma 6 mean 10.8/255,
vignette 50 mean 3.4/255 (RGB-multiply model; YUV model
0.56/255 on that frame), range blur sigma 4 mean 7.9/255. The
synthetic-frame tolerance above isolates the effect math; the
testsrc2 numbers are the honest worst case.

## Fallback routing (app)

`EditorController` loads every grade LUT and the canvas
background image, then builds the preview program each refresh.
A graph the shader cannot honour (unresolved spill type,
missing LUT or background image, text node,
polygon/brush mask, canvas transform + motion, library
effects, animated effect keyframes, post sharpness without
Impeller, …) renders one frame through the identical export
graph (`compileGraph` + post chain) and labels it
`FFmpeg graph still (preview = export): <reasons>` in the
stage. The unfiltered clip is never shown as preview. A
decoder texture is never used while effects are active.

## Decoder texture on iOS/macOS/desktop (audit + slice 10)

Identity-graph decoder texture is now implemented on Android,
iOS and macOS (native bridges, compile/CI evidence only, device
NOT RUN); effected live preview and desktop decoder texture are
not, and are not faked. Detail: docs/DECODER_TEXTURE_PREVIEW.md.

- Flutter fragment shaders sample only `ui.Image`
  (`FragmentShader.setImageSampler`). There is no Dart API to
  sample an external platform texture (Android SurfaceTexture,
  iOS/macOS `CVPixelBuffer`, desktop GL/D3D texture) inside a
  custom fragment shader, on any platform.
- **iOS/macOS identity-graph texture** landed in slice 10 as
  native work: AVPlayer + `AVPlayerItemVideoOutput`
  (`copyPixelBuffer`) feeding a `FlutterTexture`
  (`CVPixelBuffer`) registered with the texture registry, the
  same method channel as Android, zero-tolerance seek,
  rotation metadata failing open to the still path, dispose/
  timeout handling. Device proof still NOT RUN. Effected graphs
  would additionally need a native Metal compositor running the
  same shader math over the pixel buffer — spike concluded that
  port + measured parity + device fps is its own slice; the
  tested capability/parity seam is in
  `lib/preview/native_compositor.dart`, effected=false
  everywhere today.
- **Desktop (Windows/Linux)** has no standard Flutter decoder
  texture: identity preview would need a native plugin wrapping
  Media Foundation (Windows) or GStreamer/VAAPI (Linux) decode
  into the embedder's external-texture registrar, with
  per-embedder texture-type constraints; effected preview needs
  a native GL/D3D compositor. That is a native-engine slice,
  not a Dart slice.
- Until a compositor lands and is device-proven, effected
  graphs on every platform and all graphs on desktop keep the
  labelled FFmpeg-still → shader path (reason shown in the
  stage); Android/iOS/macOS use decoder texture for identity
  graphs only.

## NOT RUN

- Real GPU/device shader execution and frame-vs-export parity
  on hardware (all platforms), preview fps/thermal.
- Impeller whole-frame `ImageFilter.shader` execution on a
  real device (headless compile + CPU reference only).
- Real green-screen footage chroma/despill quality; real-footage
  blur/mask/denoise quality.
- iOS/macOS decoder-texture device playback/seek/rotation;
  desktop decoder texture; native GL/Metal compositor for
  effected live preview (spike + seam only).
