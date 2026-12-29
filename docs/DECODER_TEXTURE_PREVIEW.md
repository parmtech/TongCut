# Decoder-texture preview frame source

Status: Dart abstraction + Android + iOS/macOS implementations
landed (slice 10 added iOS/macOS); **real-device proof NOT RUN**
on every platform. Headless tests and CI builds are not device
GPU proof. Effected live-video preview (native GL/Metal
compositor) is **not implemented** — spike findings + tested seam
below, labelled still fallback carries effected graphs.

## The constraint that shapes this slice

Flutter fragment shaders sample only `ui.Image`
(`FragmentShader.setImageSampler`). There is no Dart API to sample
an external platform texture — Android SurfaceTexture or iOS
CVPixelBuffer — inside a custom fragment shader. So a hardware
decoder texture cannot feed the existing I2 GPU shader preview
directly, and showing the raw texture under a filter/colour/
transform graph would display the unfiltered clip as if it were
the result, breaking preview = export.

Lifting this needs a native compositor (Android GL external-OES /
iOS-macOS Metal) running the same shader math over the decoder
texture, with measured parity against export. That is a future
slice with its own device gates; it is not claimed here.

Slice 10 (preview parity II) acted on that audit: iOS/macOS
identity-graph decoder texture is now implemented natively
(below). The native-compositor spike concluded a true effected
compositor is **not honestly achievable/verifiable in one slice
without a device**: it must re-implement the whole preview
shader (134 uniforms, baked grade LUTs, blur/mask/chroma/range
passes — docs/PREVIEW_PARITY.md) in GLSL-ES external-OES
(Android) and MSL over a CVMetalTexture (iOS/macOS), plumb
resolved uniforms + LUT textures from Dart per frame, render
into a second platform texture, and prove preview-vs-export
parity with measured numbers plus device fps. Shipping an
unmeasured subset (e.g. colour-eq only) would either mislabel
the preview or fork the effect math — both break preview =
export. So slice 10 delivers the tested seam instead
(`lib/preview/native_compositor.dart`): native
`compositorCapabilities` on the existing channel (Android and
iOS/macOS answer identity=true, effected=false with reason),
capability parsing that defaults to "no", and a gate requiring
BOTH a native effected claim AND measured parity before
selection may route an effected graph to a decoder texture.
The controller never passes that gate today.

Windows/Linux decoder texture was assessed and is **NOT DONE**:
there is no standard Flutter decoder texture on desktop. A
clean path would need a native plugin wrapping Media Foundation
+ D3D11 shared texture (Windows) or GStreamer/VAAPI + GL/EGL
image (Linux) into the embedder external-texture registrar,
with per-embedder texture-type constraints, a new native
dependency + licensing review (GStreamer), and device proof.
That is a native-engine slice of its own; a stub that pretends
would be worse than the labelled FFmpeg-still fallback, which
stays on Windows/Linux with the reason shown.

## What landed

- `apps/tongcut/lib/preview/frame_source.dart` — frame-source
  abstraction + selection:
  - `graphIsVisualIdentity`: true only when every graph node is
    audio-only or identity-valued **and** source aspect matches
    canvas aspect (export would otherwise pad). Any doubt is
    non-identity.
  - `selectPreviewFrameSource`: decoder texture **only** for
    identity graphs on a platform with an implementation;
    otherwise the FFmpeg-still shader path, with the reason
    stated. No still path + effected graph = unsupported, never
    raw. The editor stage shows the decision reason in a label
    (`preview-frame-source`).
  - `DecoderTextureSession` interface +
    `MethodChannelDecoderTextureSession`
    (`au.parmtech.tongcut/decoder_texture`): open/seek/dispose,
    failures surface as `DecoderTextureException` so the
    controller falls back with the reason stated.
- Android: `DecoderTextureBridge.kt` — MediaPlayer (MediaCodec
  hardware decode underneath) rendering into a Flutter
  `TextureRegistry.SurfaceProducer` surface, muted (preview audio
  is the separate M1 rendered mix), seek via `SEEK_CLOSEST`
  (API 26+), sessions released on dispose/activity destroy/
  surface cleanup. Dart shows it with the `Texture` widget.
  Inside a transition window the controller always takes the
  still path (the blend needs both clips' frames).
- iOS/macOS (slice 10): `DecoderTextureBridge.swift` (same source
  in both Runners) — AVPlayer (hardware decode underneath) +
  `AVPlayerItemVideoOutput` (32BGRA, Metal-compatible buffers),
  `FlutterTexture.copyPixelBuffer` with a lock-guarded cached
  last frame (paused scrub never blanks), muted, zero-tolerance
  seek clamped to duration, `textureFrameAvailable` on seek
  completion, 10 s open timeout, missing-file/no-video-track/
  load-failure errors surface to Dart for labelled fallback.
  Non-identity rotation metadata (`preferredTransform`) fails
  open to the still path rather than showing a sideways frame
  export would not produce. Registered from iOS `AppDelegate`
  (implicit-engine registrar textures) and macOS
  `MainFlutterWindow` (view-controller registrar textures);
  both Xcode projects carry the file in Sources. Compile/CI
  evidence only — no local Xcode, device run NOT RUN.
- Native-compositor seam (slice 10): `compositorCapabilities`
  on the same channel (Android + iOS/macOS, honest
  effected=false), `lib/preview/native_compositor.dart`
  capability parsing + parity gate, and the
  `nativeCompositorEffectedAvailable` selection gate (tested,
  never passed true by the controller today).
- Controller wiring: identity clip on Android opens/seeks the
  texture and skips the FFmpeg still extract; applying a filter
  disposes the texture and falls back; decoder failure falls
  back with the failure in the reason.

## Platform state (honest)

| Platform | Decoder texture | Fallback |
|---|---|---|
| Android | Implemented (MediaPlayer → SurfaceProducer), identity graphs only. Compile/CI evidence only; device playback/seek/rotation **NOT RUN** | FFmpeg still → GPU shader / CPU reference, reason labelled |
| iOS / macOS | Implemented (AVPlayerItemVideoOutput → CVPixelBuffer → FlutterTexture), identity graphs only, rotation metadata fails open to still. Compile/CI evidence only; device playback/seek/rotation **NOT RUN** | FFmpeg still → shader path, reason labelled |
| Windows / Linux | **Not implemented** (assessed slice 10, above) — native Media Foundation/D3D or GStreamer-VAAPI/GL decoder-texture plugin required | FFmpeg still → shader path, reason labelled |
| Effected graphs, all platforms | **No native GL/Metal compositor** — spike + tested seam only (above); effected live preview NOT claimed | FFmpeg still → shader / graph still, reason labelled |

## Tests

`apps/tongcut/test/frame_source_test.dart`: identity detection,
selection per platform/graph (Android/iOS/macOS identity uses
texture, effected falls back, compositor gate is the only
effected-decoder route), channel contract + error surfacing, and
controller wiring with a fake session (Android + iOS identity
opens texture and skips still extract; filter falls back +
disposes; decoder failure falls back with reason).
`apps/tongcut/test/native_compositor_test.dart`: capability
parsing defaults to "no", probe never throws, effected gate
needs claim + measured parity. Exact tallies are recorded in the
PR. These are host tests with a fake session — they prove
selection/fallback logic, not platform decoding.

## Gates still open

1. Real Android device: identity clip preview via decoder
   texture, seek accuracy, rotation metadata, surface lifecycle
   (background/foreground), fps/memory. NOT RUN.
2. Native GL/Metal compositor so effected graphs can use the
   decoder texture through the same shader math, with measured
   preview-vs-export parity. Spike + seam landed (slice 10);
   compositor itself not started — needs the shader-math port,
   per-frame uniform/LUT plumbing, synthetic-frame parity
   measurement and device fps gates.
3. Real iOS/macOS device: identity clip preview via decoder
   texture, seek accuracy, rotation-metadata fallback,
   background/foreground lifecycle, fps/memory. NOT RUN.
4. Desktop decoder texture (Windows Media Foundation/D3D,
   Linux GStreamer-VAAPI/GL). Assessed, not started.
