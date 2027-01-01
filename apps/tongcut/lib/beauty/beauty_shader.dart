import 'dart:ui' as ui;

import 'package:tongcut_beauty/tongcut_beauty.dart';

/// GPU beauty preview renderer (slice C, blueprint 4.2/4.5).
///
/// Runs `shaders/tongcut_beauty.frag` (Impeller fragment program)
/// over a real frame for responsive slider preview. It is an
/// *approximation* of the CPU reference pipeline (ellipse-region
/// makeup, edge-aware blur smoothing, gentle pinch reshape);
/// export and photo PNG still use the CPU reference
/// (`applyBeautyToFrame`), so GPU preview must be labelled as a
/// preview approximation, never pixel-identical to export.
/// Any shader load/render failure returns a labelled fallback
/// result so callers keep the CPU path instead of a blank frame.
const String kBeautyShaderAsset = 'shaders/tongcut_beauty.frag';

/// Uniform names in shader declaration order (sampler excluded;
/// it is set via setImageSampler). Drift-tested against the .frag.
const List<String> kBeautyShaderUniforms = [
  'uSize',
  'uFaceBox',
  'uControl',
  'uSkin',
  'uDetail',
  'uMakeup',
  'uReshape',
  'uLipColour',
  'uBlushColour',
];

/// Packed float uniforms in declaration order for [settings]/[face].
/// Pure and deterministic so the packing is unit-testable without
/// a GPU. [face] null => uFacePresent 0 (landmark passes no-op in
/// shader; portrait light still applies, matching the CPU plan).
List<double> beautyShaderUniformValues(
  BeautySettings settings, {
  required double width,
  required double height,
  FaceLandmarkSet? face,
  double beforeAfterMix = 1.0,
  double timeSeconds = 0,
}) {
  double n(BeautyParameter p) => settings.normalised(p);
  final box = face?.boundingBox;
  final lip =
      settings.colourOf(BeautyColourSlot.lipstick)?.normalised ??
      const [0.0, 0.0, 0.0, 0.0];
  final blush =
      settings.colourOf(BeautyColourSlot.blush)?.normalised ??
      const [0.0, 0.0, 0.0, 0.0];
  return [
    width, height, // uSize
    box?.left ?? 0, box?.top ?? 0, box?.right ?? 0, box?.bottom ?? 0,
    face == null ? 0 : 1, beforeAfterMix, timeSeconds,
    n(BeautyParameter.portraitLight), // uControl
    n(BeautyParameter.skinSmooth), n(BeautyParameter.blemishRemoval),
    n(BeautyParameter.darkCircleReduction),
    n(BeautyParameter.teethWhitening), // uSkin
    n(BeautyParameter.eyeBrightening), n(BeautyParameter.lipstick),
    n(BeautyParameter.blush), n(BeautyParameter.eyeshadow), // uDetail
    n(BeautyParameter.eyeliner), n(BeautyParameter.brows),
    n(BeautyParameter.lashes), n(BeautyParameter.contactLenses),
    // uMakeup
    n(BeautyParameter.faceSlim), n(BeautyParameter.jawReshape),
    n(BeautyParameter.cheekReshape), n(BeautyParameter.chinReshape),
    // uReshape
    ...lip, // uLipColour
    ...blush, // uBlushColour
  ];
}

/// Result of a GPU beauty render attempt.
class BeautyShaderResult {
  const BeautyShaderResult({this.image, this.fallbackReason});

  /// Rendered frame, or null when [fallbackReason] is set.
  final ui.Image? image;

  /// Why the GPU path did not run (caller uses CPU + labels it).
  final String? fallbackReason;

  bool get usedGpu => image != null;
}

/// Lazily-loaded fragment program; safe to share.
class BeautyShaderRenderer {
  ui.FragmentProgram? _program;
  String? _loadFailure;

  Future<BeautyShaderResult> render(
    ui.Image frame,
    BeautySettings settings, {
    FaceLandmarkSet? face,
    double beforeAfterMix = 1.0,
  }) async {
    if (_loadFailure != null) {
      return BeautyShaderResult(fallbackReason: _loadFailure);
    }
    try {
      _program ??= await ui.FragmentProgram.fromAsset(kBeautyShaderAsset);
      final shader = _program!.fragmentShader();
      final values = beautyShaderUniformValues(
        settings,
        width: frame.width.toDouble(),
        height: frame.height.toDouble(),
        face: face,
        beforeAfterMix: beforeAfterMix,
      );
      for (var i = 0; i < values.length; i++) {
        shader.setFloat(i, values[i]);
      }
      shader.setImageSampler(0, frame);
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawRect(
        ui.Rect.fromLTWH(0, 0, frame.width.toDouble(), frame.height.toDouble()),
        ui.Paint()..shader = shader,
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(frame.width, frame.height);
      picture.dispose();
      shader.dispose();
      return BeautyShaderResult(image: image);
    } on Object catch (e) {
      _loadFailure =
          'GPU beauty shader unavailable ($e); '
          'CPU beauty preview used instead.';
      return BeautyShaderResult(fallbackReason: _loadFailure);
    }
  }
}

/// Shared renderer (program loads on first use).
final BeautyShaderRenderer sharedBeautyShaderRenderer = BeautyShaderRenderer();
