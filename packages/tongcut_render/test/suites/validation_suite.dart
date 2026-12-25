import 'package:tongcut_render/tongcut_render.dart';

import '../fixtures.dart';
import '../harness.dart';

RenderGraph _withNodes(List<EffectNode> nodes, {bool hasAudio = true}) =>
    RenderGraph(
      source: SourceClip(
        inputPath: 'clip.mp4',
        width: 640,
        height: 360,
        duration: const Duration(seconds: 2),
        hasAudio: hasAudio,
      ),
      canvas: const RenderCanvas(width: 640, height: 360),
      nodes: nodes,
    );

void registerValidationSuite(Harness h) {
  h.test('full graph is valid; only the text-placeholder warning fires', () {
    final report = validateGraph(fullGraph());
    h.expectTrue(report.isValid, report.toString());
    h.expectEq(report.errors.length, 0);
    h.expectEq(report.warnings.length, 1);
    h.expectTrue(report.warnings.single.message.contains('placeholder'));
  });

  h.test('bare graph is valid with no warnings', () {
    final report = validateGraph(bareGraph());
    h.expectTrue(report.isValid);
    h.expectEq(report.warnings.length, 0);
  });

  h.test('all errors are collected at once, none clamped away', () {
    final report = validateGraph(
      _withNodes(const [
        CropNode(left: 0.8, top: 0, width: 0.5, height: 1),
        TransformNode(scale: 0, opacity: 1.5),
        ColourEqNode(brightness: 2, contrast: -1, saturation: 9),
        FilterPresetNode(preset: FilterPreset.vivid, intensity: 2),
      ]),
    );
    h.expectFalse(report.isValid);
    // crop overflow, scale, opacity, brightness, contrast, saturation,
    // intensity = 7 distinct errors.
    h.expectEq(report.errors.length, 7, report.toString());
  });

  h.test('duplicate singleton nodes are errors', () {
    final report = validateGraph(
      _withNodes(const [
        CropNode(left: 0, top: 0, width: 0.5, height: 0.5),
        CropNode(left: 0, top: 0, width: 0.5, height: 0.5),
        AudioNode(),
        AudioNode(),
      ]),
    );
    h.expectEq(report.errors.length, 2, report.toString());
    h.expectTrue(
      report.errors.every((e) => e.message.contains('duplicate')),
    );
  });

  h.test('audio node without source audio is an error', () {
    final report = validateGraph(
      _withNodes(const [AudioNode(volume: 0.5)], hasAudio: false),
    );
    h.expectFalse(report.isValid);
    h.expectTrue(report.errors.single.message.contains('hasAudio'));
  });

  h.test('fades longer than the clip are an error', () {
    final report = validateGraph(
      _withNodes(const [
        AudioNode(
          fadeIn: Duration(seconds: 1, milliseconds: 500),
          fadeOut: Duration(seconds: 1),
        ),
      ]),
    );
    h.expectFalse(report.isValid);
    h.expectTrue(report.errors.single.message.contains('exceeds'));
  });

  h.test('odd canvas is refused, not silently resized', () {
    final graph = RenderGraph(
      source: bareGraph().source,
      canvas: const RenderCanvas(width: 641, height: 360),
    );
    final report = validateGraph(graph);
    h.expectFalse(report.isValid);
    h.expectTrue(report.errors.single.message.contains('even'));
  });

  h.test('NaN / infinite values are errors', () {
    final report = validateGraph(
      _withNodes(const [
        TransformNode(scale: double.nan, rotationDegrees: double.infinity),
      ]),
    );
    h.expectEq(report.errors.length, 2, report.toString());
  });

  h.test('multi-line and empty text are errors', () {
    final report = validateGraph(
      _withNodes(const [
        TextOverlayNode(text: ''),
        TextOverlayNode(text: 'two\nlines'),
      ]),
    );
    h.expectEq(report.errors.length, 2, report.toString());
  });

  h.test('no-op / invisible / muted nodes warn but stay valid', () {
    final report = validateGraph(
      _withNodes(const [
        ColourEqNode(),
        TransformNode(opacity: 0),
        AudioNode(volume: 0),
      ]),
    );
    h.expectTrue(report.isValid, report.toString());
    h.expectTrue(report.warnings.length >= 3, report.toString());
  });

  h.test('compiling an invalid graph throws with the full report', () {
    h.expectThrows<RenderValidationException>(
      () => compileGraph(
        _withNodes(const [TransformNode(scale: -1)]),
        const RenderTarget(640, 360),
      ),
      'not compilable',
    );
  });

  h.test('odd compile target is an error', () {
    h.expectThrows<RenderValidationException>(
      () => compileGraph(bareGraph(), const RenderTarget(639, 360)),
      'even',
    );
  });
}
