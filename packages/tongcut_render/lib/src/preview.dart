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
/// What this does NOT prove: the platform GPU shader preview. That is
/// NOT RUN in this package — it is the platform layer's job, and it
/// must consume [PreviewDescriptor.nodeSummaries] (the resolved node
/// parameters) and pass its own parity test against this descriptor
/// before anyone claims GPU preview = export. The descriptor says so
/// in [PreviewDescriptor.gpuShaderPreviewStatus] so the gap cannot be
/// papered over downstream. The measured FFmpeg proxy-vs-export pixel
/// difference lives in `tool/parity_logs/` (see tool/parity_check.dart).
library;

import 'dart:math' as math;

import 'compiler.dart';
import 'ir.dart';
import 'validation.dart';

/// Honest status of the GPU shader preview for S7.
const String gpuShaderPreviewNotRun =
    'NOT RUN: GPU shader preview is platform-layer work and is not '
    'implemented or verified in tongcut_render. This descriptor is the '
    'contract it must match; do not claim GPU preview = export until '
    'the platform layer passes a parity test against it.';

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
  /// GPU preview to consume. Presets are already resolved to eq/hue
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
      ValidationReport(
        [
          ValidationIssue(
            'preview',
            'proxyScale must be in (0, 1], got $proxyScale',
          ),
        ],
        const [],
      ),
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
    nodeSummaries: [
      for (final node in graph.nodes) _summarizeNode(node),
    ],
    warnings: compiled.warnings,
  );
}

Map<String, Object?> _summarizeNode(EffectNode node) => switch (node) {
      CropNode() => node.toJson(),
      TransformNode() => node.toJson(),
      ColourEqNode() => {
          'type': node.type,
          'params': node.params.toJson(),
        },
      FilterPresetNode() => {
          'type': node.type,
          'preset': node.preset.name,
          'intensity': node.intensity,
          'params': node.resolvedParams.toJson(),
        },
      TextOverlayNode() => {
          ...node.toJson(),
          'placeholder': true,
        },
      AudioNode() => node.toJson(),
    };
