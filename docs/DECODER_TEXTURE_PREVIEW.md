# Decoder-texture preview frame source

Status: Dart abstraction + Android implementation landed;
**real-device proof NOT RUN** on every platform. Headless tests
and CI builds are not device GPU proof.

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
- Controller wiring: identity clip on Android opens/seeks the
  texture and skips the FFmpeg still extract; applying a filter
  disposes the texture and falls back; decoder failure falls
  back with the failure in the reason.

## Platform state (honest)

| Platform | Decoder texture | Fallback |
|---|---|---|
| Android | Implemented (MediaPlayer → SurfaceProducer), identity graphs only. Compile/CI evidence only; device playback/seek/rotation **NOT RUN** | FFmpeg still → GPU shader / CPU reference, reason labelled |
| iOS / macOS | **Not implemented** — AVPlayerItemVideoOutput/Metal gate open | FFmpeg still path, reason labelled |
| Windows / Linux | Not implemented | FFmpeg still path, reason labelled |

## Tests

`apps/tongcut/test/frame_source_test.dart`: identity detection,
selection per platform/graph, channel contract + error surfacing,
and controller wiring with a fake session (identity opens texture
and skips still extract; filter falls back + disposes; decoder
failure falls back with reason). Exact tallies are recorded in
the PR and docs/STATUS.md. These are host tests with a fake
session — they prove selection/fallback logic, not Android
decoding.

## Gates still open

1. Real Android device: identity clip preview via decoder
   texture, seek accuracy, rotation metadata, surface lifecycle
   (background/foreground), fps/memory. NOT RUN.
2. Native GL/Metal compositor so effected graphs can use the
   decoder texture through the same shader math, with measured
   preview-vs-export parity. Not started.
3. iOS/macOS AVPlayerItemVideoOutput texture implementation.
   Not started.
4. Desktop decoder texture. Not started.
