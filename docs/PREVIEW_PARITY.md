# Shader-preview parity

Status (preview parity I, 2026-12-29; slice A partial-close,
2027-01-01; slice F + slice H, 2027-01-02): the live shader now carries the full colour grade
(HSL exact `huesaturation` model / curves / wheels / LUT baked
into a lattice texture; combined grade budgeted since
slice F), grain (YUV-plane model, per-channel stats
budgeted), green/blue despill incl. expand (exact point
formulas), cross-patch non-local-means denoise (labelled `nlmeans`
approximation, slice H), polygon/brush masks (baked alpha texture),
effect-library stacks (28 of 38 presets in-shader, slice H),
canvas blur/image backgrounds, and — via a
second whole-frame shader pass (Impeller
`ImageFilter.shader`) — range effects and adjustment layers
over the composited stage including overlay/text, as export
applies them over the whole frame. Shaped xfade transitions
preview with measured alpha geometry for every pack primitive
plus slice-H outgoing sampling terms (squeeze/zoomin scale,
fadegrays two-sided channel-average desaturation, slice
identity sampling, pixelize integer cells; remaining
approximations labelled below). Effected preview remains
still-based; a byte-bounded LRU still cache removes redundant
FFmpeg extraction on slider edits/playhead revisits.
**Real GPU/device execution NOT RUN** — headless shader compile
+ pixel renders, CPU-reference math (identical formulas) vs
FFmpeg export, and synthetic frames are the evidence here, not
a device frame. Impeller whole-frame execution on device is
likewise NOT RUN.

## What the shaders carry

Base shader (`shaders/tongcut_preview.frag`, 158 uniform
floats, samplers 0 source / 1 pre grade LUT / 2 post grade LUT
/ 3 canvas background image / 4 baked polygon-brush mask alpha; sampler names carry their index
because impellerc assigns sampler indices alphabetically).
Uniforms are resolved in `tongcut_render`
`buildGpuPreviewProgram` from the export graph +
`ShaderPreviewEffects`, the identical stored state export
compiles:

- **Live grade via baked LUT textures.** Point-operation stage
  groups (adjustment incl. exposure/temperature/tint/
  highlights/shadows/fade, HSL, curves, wheels, `.cube` LUT,
  filter presets, adjustment layers with opacity mix) compose
  in Dart in export order and bake into a lattice strip
  texture (49³, 2401×49; collapse-capable wheels/tint grades
  bake split 65³, 4225×195, slice H — exact / smooth-extension
  / signed-margin thirds, sampling picks the half by the
  interpolated margin sign so interpolation never mixes
  across the grey-collapse discontinuity; hardware bilinear
  in R/G, manual mix across blue slices). Two groups: pre-transform clip stages and
  post-transform range/adjustment stages. Basic-only groups
  keep the exact stage uniforms; a group bakes when it has an
  advanced point grade, an adjustment layer, or >8 stages.
  Multiple different `.cube` LUTs are supported (clip LUT in
  the pre group, adjustment LUT in the post group); missing
  parsed LUT data refuses preview instead of showing ungraded.
  Bake error on the extreme test grade (dense 33³ offset
  grid, slice H): single 49³ mean 0.912/255, split 65³ mean
  0.388/255; max 92.7/255 both — the discontinuity jump
  itself inside the boundary cell, recorded, not hidden
  (slice F frame-grid mean was 2.17/255).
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
  1.575/255 budgeted). Slice F closed the extreme combined
  grade (~25/255 -> 2.505/255, budgeted; without HSL
  25.824 -> 2.163): the breakdown was (1) CPU clamping
  between exposure/temperature where the FFmpeg chain
  carries >1 headroom in 16-bit formats, (2) the
  colorbalance highlight-weight table tail — weights plateau
  at full to white, the apparent fall-off was 8-bit clipping
  of the positive probe offset, and (3) FFmpeg colorbalance
  pl=1 collapsing to grey at original lightness when any
  channel leaves 0..1 after the offsets (measured:
  (124,249,150) with gh=0.04 exports flat grey 186), now
  modelled exactly in `applyColorBalanceRgb`.
- **Grain**: YUV-plane hash noise (slice F). Export
  `noise=alls:allf=t+u` adds uniform ±alls/2 to each Y/U/V
  plane (U/V half-resolution in yuv420p); converted to RGB
  with limited-range coefficients that predicts per-channel
  std R/G/B 17.1/12.7/20.2 at alls=30 — exactly the measured
  values. Shader + CPU generate Y per pixel and U/V per 2×2
  block and combine with those coefficients. Parity tool
  budgets per-channel std delta (0.369/255 measured, budget
  1.5) and aggregate std delta (0.252); mean delta
  2.403/255 is the export YUV limited-range conversion bias,
  recorded. Pattern is a different temporal sample (diff
  mean 19.167/255 at grain 50, recorded). Integer-hash grain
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
- **Denoise**: cross-patch non-local-means approximation of
  `nlmeans` (slice H: 13×13 candidates, spatial sigma 6
  texels, candidate weight from the mean squared difference
  over a 5-tap cross patch, range sigma 0.01·s+0.01;
  grid-searched against FFmpeg `nlmeans` on two 160×120
  noisy frames — summed mean abs diff over s6/s10/s20 × both
  frames 19.75 vs 20.15 for the slice-F bilateral; full 3×3
  patch 19.89, radius-8 19.58 at much higher tap cost).
  Parity frame s6/s10/s20: 1.935/2.120/2.591/255. Still
  labelled an approximation in the UI, not nlmeans. Skipped
  while clip/range blur is active, CPU mirrors.
- **Effect-library stacks** (slice H): 28 of 38 video/body/
  photo presets preview live in the shader (base stack in
  the base shader, effect-range stack in the whole-frame
  pass), max 4 ops with at most one spatial op; point ops
  before the spatial op apply to its neighbour samples
  (prefix), point ops after apply to its result. Temporal
  presets (trail/echo/scroll/motion/pulse/strobe/glitch),
  oversized and multi-spatial stacks stay on the labelled
  FFmpeg graph still; overlay stacks remain
  outline/export-applied. Export plane semantics are
  modelled where they bite: screen presets screen each
  limited-YUV plane with mix factor 1−effectShare (FFmpeg
  `blend` all_opacity), backdrop-blur/colour-centre use
  maskedmerge semantics (luma by mask, chroma averaged),
  thermal interpolates the measured yuv420p pseudocolor
  turbo ramp by luma, pixelate/halftone box-average the
  block. Representative parity at strength 0.7 below; edge/
  blur ops remain labelled Sobel/Gaussian approximations of
  `edgedetect`/`gblur`. Library neighbours are staged
  colour (not blurred/vignetted/grained/despilled
  neighbours) — labelled ordering limitation.
- **Canvas backgrounds**: blur = cover fill from the source
  frame, 13×13 Gaussian, dim; image = cover sample of the
  decoded background image, dim. A missing background image
  refuses to the labelled graph still. Canvas transform +
  transform/motion node stays on the graph still.
- **Blur / mask / chroma key / vignette / sharpen** as before
  (13×13 Gaussian, mask SDF, chroma alpha × 0.45, `cos^4`
  vignette in limited-range YUV, luma unsharp).

Whole-frame shader (`shaders/tongcut_wholeframe.frag`, 34
uniform floats; sampler 0 engine stage image, 1 baked post
LUT) runs through `ui.ImageFilter.shader` + `ImageFiltered`
over base + transition + overlay/text widgets (labels,
outlines and controls stay outside). It carries range denoise
(cross-patch NLM), range blur, post sharpen, the baked post grade,
range library stacks (slice H)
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
(`tongcut_motion` `xfadePreviewAt`) for every pack primitive.
Slice F closed the remaining alpha geometry: `distance` is
the exact threshold model (alpha = p, switching to 1 at
p > 1 − d where d is the limited-YUV colour distance/255;
verified on 9 colour pairs), slices are the exact 10-strip
coverage model c = clamp(0.5+0.5·sin(clamp(k+15p−12,−2,2)·π/4))
(hrslice/vdslice are exact pixel mirrors), fadeblack/white
coefficients are measured 0.05-step tables (fadeblack mean
0.189/255), hard wipe/squeeze edges use xfade's pixel/size
convention (exact), radial/circle progress remaps refit
(1.266/1.404), pixelize block = 0.0375·width·sin²(πp) and
hblur sigma = 0.31·width·sin²(πp) refit from coordinate
frames, zoomin alpha = smoothstep((p−0.5)/0.5) with scale
1/(2p−1). Slice H measured the sampling terms on coordinate
frames (A=B x/y gradient, 64×48): within-strip slice
sampling is identity (0.000/255, all four slice primitives
— no offset to reproduce); squeeze outgoing frame scales by
1−p into the centre band (squeezeh 0.799, squeezev 0.646);
zoomin outgoing magnifies 1/(1−2p) in the first half and
stays magnified under the fade (2.194); fadegrays
desaturates both sides separately toward the channel
average (outgoing cos²((π/2)·min(p/0.2,1)), incoming
sin²((π/2)·min(p/0.8,1)); red→blue two-sided case
0.564/255); pixelize box-averages an integer cell grid
(64px: 27 cells at p=0.5, 53 at p=0.25; cell case
1.944/255, FFmpeg scaler cell phase labelled). `packages/tongcut_motion/tool/xfade_parity_check.dart`
measures model vs FFmpeg xfade alpha (64×48, yuv420p,
p=0.25/0.5/0.75, both directions), all primitives budgeted
at 20/255: distance/slices/wipe/slide/squeeze/dissolve
≤0.111, diag worst at 6.286, vuslice/vdslice 7.083/8.854
(strip-boundary rounding at 48px height), everything else
≤2.659. Labelled approximations remaining: pixelize cell phase,
distance with the widget's assumed mid colour distance,
diag/radial alpha fits, vuslice/vdslice strip-boundary
rounding.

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
Run 2027-01-02 (slice H): RESULT PASS (all shader-carried
cases within 4.0/255, incl. library + lattice cases below).

| Case | Mean abs diff /255 | Max | Route |
|---|---|---|---|
| blur sigma 2 | 2.325 | 36 | shader |
| blur sigma 6 | 3.908 | 36 | shader |
| mask circle | 1.252 | 107 | shader |
| mask rect | 1.506 | 109 | shader |
| mask linear | 1.142 | 112 | shader |
| mask polygon (baked alpha) | 1.011 | 93 | shader (slice F) |
| mask brush (baked alpha) | 1.020 | 38 | shader (slice F) |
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
| denoise cross-patch s=6 | 1.935 | 110 | shader (labelled approx, slice H) |
| denoise cross-patch s=10 | 2.120 | 87 | shader (labelled approx, slice H) |
| denoise cross-patch s=20 | 2.591 | 88 | shader (labelled approx, slice H) |
| library sepia (0.7) | 0.419 | 1 | shader library op (slice H) |
| library invert (0.7) | 0.686 | 1 | shader library op (slice H) |
| library posterize (0.7) | 0.056 | 53 | shader library op (slice H) |
| library RGB split (0.7) | 0.000 | 0 | shader library op (slice H) |
| library pixelate (0.7) | 2.046 | 172 | shader library op, box average (slice H) |
| library sketch (0.7) | 1.709 | 255 | shader library op, Sobel approx (slice H) |
| library thermal (0.7) | 1.755 | 138 | shader library op, yuv420p ramp (slice H) |
| library dream glow (0.7) | 1.905 | 93 | shader library op, YUV screen (slice H) |
| library duotone (0.7) | 2.637 | 54 | shader library op (slice H) |
| library silhouette (0.7) | 2.827 | 171 | shader library op (slice H) |
| library backdrop blur (0.7) | 3.353 | 70 | shader library op, maskedmerge model (slice H) |
| library stack sepia+posterize | 0.460 | 53 | shader library stack (slice H) |
| library range sepia | 0.419 | 1 | whole-frame library op (slice H) |
| grade lattice split 65³ bake | 0.388 | 92.7 | vs exact point math, dense grid (single 49³ mean 0.912; max = discontinuity jump, slice H) |
| canvas blur background | 1.867 | 104 | shader |
| whole-frame range preset + adjustment (opacity 0.7) over overlay block | 1.145 | 7 | whole-frame shader |
| grain 50 pattern diff | 19.167 | 150 | shader grain (pattern differs, recorded) |
| grain 50 stats | std delta 0.252, per-channel max 0.369 | mean delta 2.403 | shader grain YUV-plane model (std budgeted 1.5; mean = YUV bias) |
| HSL extreme six-band | 1.575 | 57 | shader (exact huesaturation model) |
| HSL moderate bands | 1.398 | 110 | shader |
| advanced grade without HSL | 2.163 | 104 | shader (breakdown, budgeted slice F) |
| extreme combined grade incl. HSL | 2.505 | 104 | shader (budgeted slice F) |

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
canvas transform + motion, temporal/oversized/multi-spatial
library stacks (carried stacks preview in-shader, slice H),
animated effect keyframes, post sharpness without
Impeller, …; polygon/brush masks are shader-carried since
slice F via a baked alpha texture, sampler 4) renders one frame through the identical export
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
