/// Preview frame-source selection (decoder-texture slice).
///
/// The editor preview needs a decoded source frame for the clip at
/// the playhead. Two honest sources exist:
///
/// 1. **Platform decoder texture** — Android `MediaPlayer`
///    (MediaCodec underneath) rendering into a Flutter
///    `TextureRegistry.SurfaceProducer` surface, or iOS/macOS
///    `AVPlayer` + `AVPlayerItemVideoOutput` feeding a
///    `FlutterTexture` `CVPixelBuffer`, shown with the `Texture`
///    widget. Hardware decoded.
/// 2. **FFmpeg still frame** — the existing path: FFmpeg extracts a
///    still, Dart decodes it to a `ui.Image`, and the I2 fragment
///    shader renders the export [RenderGraph] over it.
///
/// Why the decoder texture cannot simply feed the shader: Flutter's
/// fragment-shader sampler (`FragmentShader.setImageSampler`) only
/// accepts a `ui.Image`. There is no Dart API to sample an external
/// platform texture (Android SurfaceTexture / iOS CVPixelBuffer) in
/// a custom fragment shader. Showing the raw decoder texture while
/// the graph carries a filter/colour/transform would display the
/// *unfiltered* clip as if it were the result, breaking the
/// preview = export rule. So [selectPreviewFrameSource] uses the
/// decoder texture **only** when the graph is visually identity
/// (texture pixels are then exactly what export produces for the
/// picture) and falls back to the FFmpeg-still shader path, with
/// the reason stated, in every other case. A future native
/// GL/Metal compositor that runs the same shader over the external
/// texture can lift the identity restriction; until it exists and
/// is device-proven, the restriction stays.
///
/// Platform state (honest, slice 10):
/// - Android: decoder texture implemented
///   (`DecoderTextureBridge.kt`, channel
///   `au.parmtech.tongcut/decoder_texture`). Compile/CI evidence
///   only — real-device playback/seek is NOT RUN.
/// - iOS/macOS: decoder texture implemented
///   (`DecoderTextureBridge.swift`, same channel;
///   AVPlayerItemVideoOutput -> CVPixelBuffer -> FlutterTexture),
///   identity graphs only, non-identity rotation metadata fails
///   open to the still path. Compile/CI evidence only —
///   real-device playback/seek is NOT RUN.
/// - Windows/Linux desktop: no decoder-texture implementation
///   (Media Foundation / GStreamer-VAAPI native plugin required;
///   see docs/DECODER_TEXTURE_PREVIEW.md); selection falls back.
/// - Effected graphs: no native GL/Metal compositor exists yet on
///   any platform (spike + seam: preview/native_compositor.dart).
///   Effected live preview is NOT claimed; the labelled still
///   path carries every effected graph.
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:tongcut_render/tongcut_render.dart';

/// Platforms the selection logic distinguishes.
enum PreviewPlatform { android, ios, macos, windows, linux, other }

PreviewPlatform currentPreviewPlatform() {
  if (Platform.isAndroid) return PreviewPlatform.android;
  if (Platform.isIOS) return PreviewPlatform.ios;
  if (Platform.isMacOS) return PreviewPlatform.macos;
  if (Platform.isWindows) return PreviewPlatform.windows;
  if (Platform.isLinux) return PreviewPlatform.linux;
  return PreviewPlatform.other;
}

/// Which frame source the preview stage should use.
enum PreviewFrameSourceKind {
  /// Hardware-decoded platform texture (identity graphs only).
  decoderTexture,

  /// FFmpeg-extracted still frame feeding the GPU shader / CPU
  /// reference — the pre-existing preview path.
  ffmpegStillShader,

  /// No source can honour the graph; show the reason, never the
  /// raw clip.
  unsupported,
}

/// Selection outcome plus the reason to surface in UI/logs.
class PreviewFrameSourceDecision {
  const PreviewFrameSourceDecision(this.kind, this.reason);

  final PreviewFrameSourceKind kind;
  final String reason;

  bool get usesDecoderTexture => kind == PreviewFrameSourceKind.decoderTexture;
}

/// True when [graph] changes nothing about the picture: every node
/// is audio-only or an identity visual node, and the source fills
/// the canvas exactly (same aspect), so a raw decoder-texture frame
/// is pixel-equivalent to the exported picture (modulo decoder
/// YUV→RGB conversion, which export also performs). Any doubt —
/// motion, text, crop, grade, unknown node — returns false.
bool graphIsVisualIdentity(RenderGraph graph) {
  final source = graph.source;
  final canvas = graph.canvas;
  if (source.width <= 0 || source.height <= 0) return false;
  final sourceAspect = source.width / source.height;
  final canvasAspect = canvas.width / canvas.height;
  if ((sourceAspect - canvasAspect).abs() > 0.01) return false;
  // Canvas depth (crop/flip/rotate/zoom/pan, blur/image
  // background, frame border) changes the picture; a raw texture
  // would show the untransformed clip as if it were the result.
  if (!canvas.isPlain) return false;
  // Reverse/freeze change which source frame a timeline instant
  // shows and how it moves; a forward decoder texture would play
  // the wrong direction / unfreeze. Still path maps the exact
  // source instant (labelled still-based preview).
  if (source.reversed || source.freezeFrame) return false;
  for (final node in graph.nodes) {
    final identity = switch (node) {
      AudioNode() => true,
      TransformNode() => node.isIdentity,
      MotionTransformNode() => node.isIdentity,
      ColourEqNode() => node.params.isIdentity,
      FilterPresetNode() =>
        node.intensity == 0 || node.resolvedParams.isIdentity,
      ColourGradeNode() => node.isIdentity,
      BlurNode() => node.sigma == 0,
      DenoiseNode() => node.strength == 0,
      EffectKeyframesNode() => node.isIdentity,
      CropNode() =>
        node.left == 0 && node.top == 0 && node.width == 1 && node.height == 1,
      TextOverlayNode() => false,
    };
    if (!identity) return false;
  }
  return true;
}

/// Picks the preview frame source honestly.
///
/// [decoderTextureAvailable] is whether this build/platform has a
/// decoder-texture implementation wired (Android/iOS/macOS).
/// [stillFrameAvailable] is whether the FFmpeg still path can run.
/// [nativeCompositorEffectedAvailable] is the native-compositor
/// seam (preview/native_compositor.dart): it may only be true when
/// a native GL/Metal compositor reports effected live preview AND
/// its preview-vs-export parity has been measured within budget.
/// No platform satisfies that today, so the controller never passes
/// true; the parameter exists so the gate is tested, not faked.
/// There is deliberately no "show the raw texture under effects"
/// outcome.
PreviewFrameSourceDecision selectPreviewFrameSource({
  required PreviewPlatform platform,
  required bool decoderTextureAvailable,
  required RenderGraph graph,
  bool stillFrameAvailable = true,
  bool nativeCompositorEffectedAvailable = false,
}) {
  final identity = graphIsVisualIdentity(graph);
  final hasImplementation =
      platform == PreviewPlatform.android ||
      platform == PreviewPlatform.ios ||
      platform == PreviewPlatform.macos;
  if (hasImplementation && decoderTextureAvailable) {
    if (identity) {
      return PreviewFrameSourceDecision(
        PreviewFrameSourceKind.decoderTexture,
        '${platform.name} decoder texture — identity graph, '
        'hardware frame = export picture. Device proof NOT RUN.',
      );
    }
    if (nativeCompositorEffectedAvailable) {
      return PreviewFrameSourceDecision(
        PreviewFrameSourceKind.decoderTexture,
        '${platform.name} native compositor over decoder '
        'texture — effected graph, parity measured. '
        'Device proof NOT RUN.',
      );
    }
    if (!stillFrameAvailable) {
      return const PreviewFrameSourceDecision(
        PreviewFrameSourceKind.unsupported,
        'Preview unsupported: effects cannot run over a decoder '
        'texture and no still path is available.',
      );
    }
    return const PreviewFrameSourceDecision(
      PreviewFrameSourceKind.ffmpegStillShader,
      'FFmpeg still → shader: a decoder texture cannot be '
      'sampled by the shader, and effects must apply '
      '(preview = export).',
    );
  }
  if (!stillFrameAvailable) {
    return PreviewFrameSourceDecision(
      PreviewFrameSourceKind.unsupported,
      'Preview unsupported: no decoder texture on '
      '${platform.name} and no still path available.',
    );
  }
  final reason = switch (platform) {
    PreviewPlatform.ios || PreviewPlatform.macos =>
      'FFmpeg still → shader: ${platform.name} decoder texture '
          'unavailable in this build '
          '(AVPlayerItemVideoOutput bridge not registered).',
    PreviewPlatform.windows || PreviewPlatform.linux =>
      'FFmpeg still → shader: no ${platform.name} desktop '
          'decoder texture.',
    PreviewPlatform.android =>
      'FFmpeg still → shader: Android decoder texture '
          'unavailable in this build.',
    PreviewPlatform.other =>
      'FFmpeg still → shader: no decoder texture on this '
          'platform.',
  };
  return PreviewFrameSourceDecision(
    PreviewFrameSourceKind.ffmpegStillShader,
    reason,
  );
}

/// A live decoder-texture session handle from the platform side.
class DecoderTextureHandle {
  const DecoderTextureHandle({
    required this.textureId,
    required this.width,
    required this.height,
  });

  final int textureId;
  final int width;
  final int height;
}

class DecoderTextureException implements Exception {
  DecoderTextureException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Platform decoder-texture session. One session previews one clip
/// file; [seek] moves the decoded frame. Implementations throw
/// [DecoderTextureException] on failure so the caller can fall
/// back to the still path with the reason stated — never silently.
abstract interface class DecoderTextureSession {
  Future<DecoderTextureHandle> open(String path, Duration position);
  Future<void> seek(Duration position);
  Future<void> dispose();
}

/// Session over `au.parmtech.tongcut/decoder_texture`: Android
/// MediaPlayer → SurfaceProducer (DecoderTextureBridge.kt) and
/// iOS/macOS AVPlayerItemVideoOutput → CVPixelBuffer
/// (DecoderTextureBridge.swift) speak the same contract. On
/// platforms without the native side every call throws
/// [DecoderTextureException], which selection/fallback handles.
class MethodChannelDecoderTextureSession implements DecoderTextureSession {
  MethodChannelDecoderTextureSession([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'au.parmtech.tongcut/decoder_texture';
  final MethodChannel _channel;
  int? _textureId;

  @override
  Future<DecoderTextureHandle> open(String path, Duration position) async {
    await dispose();
    try {
      final reply = await _channel.invokeMapMethod<String, Object?>('open', {
        'path': path,
        'positionMs': position.inMilliseconds,
      });
      final textureId = reply?['textureId'];
      if (textureId is! num) {
        throw DecoderTextureException(
          'Decoder texture open returned no texture id.',
        );
      }
      _textureId = textureId.toInt();
      return DecoderTextureHandle(
        textureId: _textureId!,
        width: (reply?['width'] as num?)?.toInt() ?? 0,
        height: (reply?['height'] as num?)?.toInt() ?? 0,
      );
    } on PlatformException catch (e) {
      throw DecoderTextureException(
        'Decoder texture failed: ${e.message ?? e.code}',
      );
    } on MissingPluginException {
      throw DecoderTextureException(
        'Decoder texture is not available in this build.',
      );
    }
  }

  @override
  Future<void> seek(Duration position) async {
    final id = _textureId;
    if (id == null) return;
    try {
      await _channel.invokeMethod<void>('seek', {
        'textureId': id,
        'positionMs': position.inMilliseconds,
      });
    } on PlatformException catch (e) {
      throw DecoderTextureException(
        'Decoder texture seek failed: ${e.message ?? e.code}',
      );
    } on MissingPluginException {
      throw DecoderTextureException(
        'Decoder texture is not available in this build.',
      );
    }
  }

  @override
  Future<void> dispose() async {
    final id = _textureId;
    _textureId = null;
    if (id == null) return;
    try {
      await _channel.invokeMethod<void>('dispose', {'textureId': id});
    } on PlatformException {
      // Disposing a dead session is not an error.
    } on MissingPluginException {
      // Same: nothing was open through a missing plugin.
    }
  }
}

/// Whether this build wires a decoder-texture implementation for
/// [platform]. Android + iOS + macOS (identity graphs only;
/// device proof NOT RUN on all three). Windows/Linux are honest
/// fallbacks until a native decoder-texture plugin lands.
bool decoderTextureImplementedFor(PreviewPlatform platform) =>
    platform == PreviewPlatform.android ||
    platform == PreviewPlatform.ios ||
    platform == PreviewPlatform.macos;
