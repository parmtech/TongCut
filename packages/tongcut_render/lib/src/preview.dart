/// Preview descriptor: the same [RenderGraph], compiled by the same
/// compiler, at proxy scale.
///
/// Parity argument (by construction):
/// 1. There is one IR and one compiler ([compileGraph]).
/// 2. Export = compileGraph(graph, canvasSize).
/// 3. Preview = compileGraph(graph, canvasSize * proxyScale).
/// So every effect, in the same order, with the same parameters, is in
/// both filtergraphs; only dimension-bearing numbers (scale/pad/
/// drawtext geometry) differ. [PreviewDescriptor.graphHash] equals the
/// export [CompiledRender.graphHash], and at proxyScale 1.0 the two
/// filtergraph strings are byte-identical (asserted in tests).
///
/// The GPU shader preview (I2, `shader_preview.dart`) consumes the
/// same graph directly; this descriptor remains the FFmpeg proxy
/// preview and the fallback for graphs the shader cannot honour
/// (text, too many colour stages). What is still NOT RUN is real
/// GPU/device execution of the shader — see
/// [PreviewDescriptor.gpuShaderPreviewStatus]. The measured FFmpeg
/// proxy-vs-export pixel difference lives in `tool/parity_logs/`
/// (see tool/parity_check.dart); CPU-reference-vs-export shader
/// parity lives in `tool/shader_parity_logs/`.
library;

import 'dart:math' as math;

import 'compiler.dart';
import 'ir.dart';
import 'validation.dart';

/// Honest status of the GPU shader preview after I2: implemented
/// (shader + uniforms + CPU reference + app widget), compile-proven
/// by platform builds, but real GPU/device execution is NOT RUN.
const String gpuShaderPreviewNotRun =
    'NOT RUN on device: GPU shader preview is implemented in '
    'shader_preview.dart and the app widget, and the shader compiles '
    'in platform builds, but no real GPU/device frame has been '
    'compared against export yet. Do not claim on-device '
    'preview = export until the device matrix passes; the platform '
    'texture frame source is also still to be wired to import.';

/// Everything the preview layer needs to render [graph] at proxy scale.
class PreviewDescriptor {
  const PreviewDescriptor({
    required this.graphHash,
    required this.proxyScale,
    required this.target,
    required this.compiled,
    required this.nodeSummaries,
    required this.warnings,
  });

  /// Identical to the export compile's hash for the same graph.
  final String graphHash;

  /// 0 < proxyScale <= 1, relative to the canvas.
  final double proxyScale;

  /// Proxy pixel size (canvas * proxyScale, rounded to even).
  final RenderTarget target;

  /// The graph compiled at [target] by the export compiler.
  final CompiledRender compiled;

  /// Resolved per-node parameters, in graph order, for the platform
  /// GPU preview to consume. Presets are already resolved to colour
  /// params; geometry stays normalized so it is scale-independent.
  final List<Map<String, Object?>> nodeSummaries;

  final List<ValidationIssue> warnings;

  String get gpuShaderPreviewStatus => gpuShaderPreviewNotRun;

  /// FFmpeg args that render this preview to [outputPath] (proxy
  /// encode settings: faster preset, higher CRF than export). Used by
  /// the parity tool; the app preview itself is the GPU layer's job.
  List<String> previewArgs(RenderGraph graph, String outputPath) =>
      buildArgsForCompiled(
        graph,
        compiled,
        ExportSettings(outputPath: outputPath, crf: 23, preset: 'veryfast'),
      );
}

/// Builds the preview descriptor for [graph] at [proxyScale].
///
/// Throws [RenderValidationException] for an invalid graph or a
/// proxyScale outside (0, 1] — preview never silently falls back to
/// full size or to an unfiltered clip.
PreviewDescriptor buildPreviewDescriptor(
  RenderGraph graph, {
  double proxyScale = 0.5,
}) {
  if (proxyScale.isNaN ||
      proxyScale.isInfinite ||
      proxyScale <= 0 ||
      proxyScale > 1) {
    throw RenderValidationException(
      ValidationReport([
        ValidationIssue(
          'preview',
          'proxyScale must be in (0, 1], got $proxyScale',
        ),
      ], const []),
    );
  }
  int even(double value) => math.max(2, (value / 2).round() * 2);
  final target = RenderTarget(
    even(graph.canvas.width * proxyScale),
    even(graph.canvas.height * proxyScale),
  );
  final compiled = compileGraph(graph, target);
  return PreviewDescriptor(
    graphHash: graph.graphHash,
    proxyScale: proxyScale,
    target: target,
    compiled: compiled,
    nodeSummaries: [for (final node in graph.nodes) _summarizeNode(node)],
    warnings: compiled.warnings,
  );
}

Map<String, Object?> _summarizeNode(EffectNode node) => switch (node) {
      CropNode() => node.toJson(),
      TransformNode() => node.toJson(),
      MotionTransformNode() => {
          ...node.toJson(),
          'animated': node.isAnimated,
          'atStart': node.evaluateAt(0).toJson(),
        },
      ColourEqNode() => {'type': node.type, 'params': node.params.toJson()},
      FilterPresetNode() => {
          'type': node.type,
          'preset': node.preset.name,
          'intensity': node.intensity,
          'params': node.resolvedParams.toJson(),
        },
      ColourGradeNode() => {
          ...node.toJson(),
          'advanced': node.hasAdvanced,
          'basicParams': node.basicParams.toJson(),
        },
      BlurNode() => node.toJson(),
      DenoiseNode() => node.toJson(),
      EffectKeyframesNode() => {
          ...node.toJson(),
          'atStart': {
            'blur': node.evaluateAt(0).blur,
            'denoise': node.evaluateAt(0).denoise,
            'brightness': node.evaluateAt(0).brightness,
            'contrast': node.evaluateAt(0).contrast,
            'saturation': node.evaluateAt(0).saturation,
            'effectOpacity': node.evaluateAt(0).effectOpacity,
          },
        },
      TextOverlayNode() => {...node.toJson(), 'placeholder': true},
      AudioNode() => node.toJson(),
    };
