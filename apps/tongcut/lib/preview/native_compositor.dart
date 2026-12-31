/// Native compositor seam (preview parity II, slice 10 spike).
///
/// Effected live-video preview needs a native compositor: Flutter
/// fragment shaders sample only `ui.Image`, so the decoder texture
/// (Android SurfaceTexture / iOS-macOS CVPixelBuffer) cannot feed
/// the existing shader. The spike conclusion (full findings in
/// docs/DECODER_TEXTURE_PREVIEW.md): a true compositor must
/// re-implement the whole preview shader math (138 uniforms, baked
/// grade LUTs, blur/mask/chroma/range passes) in GLSL-ES external-
/// OES (Android) or MSL over a CVMetalTexture (iOS/macOS), plumb
/// the resolved uniforms/LUT textures from Dart per frame, render
/// into a second platform texture, and prove preview-vs-export
/// parity with measured numbers on synthetic frames plus device
/// fps. That is not honestly achievable — or verifiable without a
/// device — inside this slice, so **no effected live preview is
/// claimed or enabled**. Effected graphs keep the labelled
/// FFmpeg-still → shader path (preview = export).
///
/// What this file is: the tested seam a future compositor must
/// satisfy before selection may route an effected graph to a
/// decoder texture.
/// - Native side answers `compositorCapabilities` on the existing
///   `au.parmtech.tongcut/decoder_texture` channel with
///   `{identityDecoderTexture, effectedLivePreview, backend,
///   reason}`. The iOS/macOS bridge answers honestly today:
///   identity true, effected false, with the reason.
/// - [effectedDecoderTextureAllowed] additionally requires
///   measured parity. A capability claim alone never enables it.
/// - `selectPreviewFrameSource` only takes the effected-decoder
///   branch when its `nativeCompositorEffectedAvailable` gate is
///   passed true; the controller does not pass it today.
library;

import 'package:flutter/services.dart';

import 'frame_source.dart';

/// What a platform's native preview stack claims it can do.
/// Every field defaults to the honest "no" — a missing or
/// malformed reply is never read as a capability.
class NativeCompositorCapabilities {
  const NativeCompositorCapabilities({
    this.identityDecoderTexture = false,
    this.effectedLivePreview = false,
    this.backend = '',
    this.reason = 'No native compositor reported.',
  });

  factory NativeCompositorCapabilities.fromMap(Map<Object?, Object?>? map) {
    if (map == null) return const NativeCompositorCapabilities();
    return NativeCompositorCapabilities(
      identityDecoderTexture: map['identityDecoderTexture'] == true,
      effectedLivePreview: map['effectedLivePreview'] == true,
      backend: map['backend'] is String ? map['backend'] as String : '',
      reason: map['reason'] is String && (map['reason'] as String).isNotEmpty
          ? map['reason'] as String
          : 'Native compositor gave no reason.',
    );
  }

  /// Decoder texture for visually-identity graphs (landed:
  /// Android, iOS, macOS; device proof NOT RUN).
  final bool identityDecoderTexture;

  /// Native GL/Metal compositor applying the export graph over
  /// the decoder texture live. False everywhere today.
  final bool effectedLivePreview;

  /// Native backend name, e.g. `AVPlayerItemVideoOutput/CVPixelBuffer`.
  final String backend;

  /// Why effected live preview is (un)available, for UI/logs.
  final String reason;
}

/// The gate selection must pass before an effected graph may use
/// a decoder texture: the native side must claim effected live
/// preview **and** preview-vs-export parity must have been
/// measured within the stated budget (docs/PREVIEW_PARITY.md).
/// Either alone is not enough — an unmeasured compositor could
/// show a picture export does not produce.
bool effectedDecoderTextureAllowed({
  required NativeCompositorCapabilities capabilities,
  required bool parityMeasuredWithinBudget,
}) => capabilities.effectedLivePreview && parityMeasuredWithinBudget;

/// Queries the native side for compositor capabilities. Never
/// throws: a missing plugin or platform error returns the honest
/// all-false capabilities with the failure as the reason, so the
/// caller falls back to the labelled still path.
abstract interface class NativeCompositorProbe {
  Future<NativeCompositorCapabilities> capabilities();
}

class MethodChannelNativeCompositorProbe implements NativeCompositorProbe {
  MethodChannelNativeCompositorProbe([MethodChannel? channel])
    : _channel =
          channel ??
          const MethodChannel(MethodChannelDecoderTextureSession.channelName);

  final MethodChannel _channel;

  @override
  Future<NativeCompositorCapabilities> capabilities() async {
    try {
      final reply = await _channel.invokeMapMethod<Object?, Object?>(
        'compositorCapabilities',
      );
      return NativeCompositorCapabilities.fromMap(reply);
    } on PlatformException catch (e) {
      return NativeCompositorCapabilities(
        reason: 'Compositor capability query failed: ${e.message ?? e.code}',
      );
    } on MissingPluginException {
      return const NativeCompositorCapabilities(
        reason:
            'No native decoder-texture bridge in this build; '
            'effected preview uses the labelled still path.',
      );
    }
  }
}
