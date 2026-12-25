import 'package:tongcut_render/tongcut_render.dart';

import '../fixtures.dart';
import '../harness.dart';

void registerPreviewSuite(Harness h) {
  h.test('preview at proxyScale 1.0 is byte-identical to export', () {
    final graph = fullGraph();
    final export = compileGraph(graph, RenderTarget.fromCanvas(graph.canvas));
    final preview = buildPreviewDescriptor(graph, proxyScale: 1.0);
    h.expectEq(preview.compiled.filterComplex, export.filterComplex);
    h.expectEq(preview.graphHash, export.graphHash);
  });

  h.test('proxy preview: same graph, same filters, smaller target', () {
    final graph = fullGraph();
    final export = compileGraph(graph, RenderTarget.fromCanvas(graph.canvas));
    final preview = buildPreviewDescriptor(graph, proxyScale: 0.5);
    h.expectEq(preview.target.width, 320);
    h.expectEq(preview.target.height, 180);
    h.expectEq(preview.graphHash, export.graphHash);
    // Same effect chain in the same order; only geometry numbers differ.
    h.expectListEq(
      preview.compiled.filterSequence,
      export.filterSequence,
    );
    h.expectNotEq(preview.compiled.filterComplex, export.filterComplex);
  });

  h.test('proxy target rounds to even dimensions', () {
    final graph = RenderGraph(
      source: bareGraph().source,
      canvas: const RenderCanvas(width: 1080, height: 1920),
    );
    final preview = buildPreviewDescriptor(graph, proxyScale: 0.333);
    h.expectTrue(preview.target.width.isEven);
    h.expectTrue(preview.target.height.isEven);
  });

  h.test('invalid proxyScale is an honest error', () {
    for (final scale in [0.0, -0.5, 1.5, double.nan]) {
      h.expectThrows<RenderValidationException>(
        () => buildPreviewDescriptor(fullGraph(), proxyScale: scale),
        'proxyScale',
      );
    }
  });

  h.test('node summaries carry resolved preset params for GPU layer', () {
    final preview = buildPreviewDescriptor(fullGraph(), proxyScale: 0.5);
    h.expectEq(preview.nodeSummaries.length, 6);
    final preset = preview.nodeSummaries[1];
    h.expectEq(preset['type'], 'filterPreset');
    h.expectEq(preset['preset'], 'vivid');
    final params = preset['params']! as Map<String, Object?>;
    // vivid saturation 1.35 at intensity 0.8 -> 1 + 0.35*0.8 = 1.28.
    h.expectClose(params['saturation']! as double, 1.28);
    final text = preview.nodeSummaries[4];
    h.expectEq(text['placeholder'], true);
  });

  h.test('GPU device execution is explicitly NOT RUN (I2 implemented)', () {
    final preview = buildPreviewDescriptor(fullGraph());
    h.expectTrue(preview.gpuShaderPreviewStatus.contains('NOT RUN'));
    h.expectTrue(gpuShaderPreviewNotRun.contains('platform'));
  });

  h.test('preview args render the proxy graph', () {
    final graph = fullGraph();
    final preview = buildPreviewDescriptor(graph, proxyScale: 0.5);
    final args = preview.previewArgs(graph, 'preview.mp4');
    h.expectTrue(args.contains(preview.compiled.filterComplex));
    h.expectEq(args.last, 'preview.mp4');
  });

  h.test('invalid graph cannot produce a preview either', () {
    final graph = RenderGraph(
      source: bareGraph().source,
      canvas: bareGraph().canvas,
      nodes: const [TransformNode(opacity: 2)],
    );
    h.expectThrows<RenderValidationException>(
      () => buildPreviewDescriptor(graph),
      'not compilable',
    );
  });
}
