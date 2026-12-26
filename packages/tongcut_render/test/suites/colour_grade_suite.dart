import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_render/tongcut_render.dart';

import '../fixtures.dart';
import '../harness.dart';

/// N4a colour grade node: graph JSON, export filtergraph (adjustment
/// / HSL / curves / LUT incl. partial-intensity split-blend),
/// preview program routing (shader basic stage vs CPU full grade)
/// and CPU grade math.
void registerColourGradeSuite(Harness h) {
  ColourGradeNode fullGrade({double lutIntensity = 1}) => ColourGradeNode(
        adjustment: colour.ColourAdjustment(
          brightness: 20,
          contrast: 10,
          saturation: -20,
          exposure: 25,
          temperature: 30,
          vignette: 40,
        ),
        hsl: colour.HslAdjustments({
          colour.HueBand.red: colour.HslBandAdjustment(saturation: 50),
          colour.HueBand.blue:
              colour.HslBandAdjustment(hue: -25, lightness: 10),
        }),
        curves: colour.CurveSet(
          master: colour.ToneCurve([
            colour.CurvePoint(0, 0),
            colour.CurvePoint(0.5, 0.6),
            colour.CurvePoint(1, 1),
          ]),
        ),
        lutPath: '/luts/own.cube',
        lutName: 'Own LUT',
        lutIntensity: lutIntensity,
      );

  RenderGraph graphWith(List<EffectNode> nodes) => RenderGraph(
        source: bareGraph().source,
        canvas: bareGraph().canvas,
        nodes: nodes,
      );

  h.test('grade node JSON round-trips through the graph', () {
    final graph = graphWith([fullGrade(lutIntensity: 0.6)]);
    final restored = RenderGraph.fromJson(graph.toJson());
    h.expectEq(restored.graphHash, graph.graphHash);
    final node = restored.nodes.single as ColourGradeNode;
    h.expectEq(node, fullGrade(lutIntensity: 0.6));
    h.expectTrue(node.hasAdvanced);
    h.expectFalse(node.isIdentity);
  });

  h.test('identity grade compiles to no colour filters', () {
    final compiled = compileGraph(
      graphWith([ColourGradeNode()]),
      const RenderTarget(640, 360),
    );
    h.expectFalse(
      compiled.filterComplex.contains('huesaturation'),
      compiled.filterComplex,
    );
    h.expectFalse(compiled.filterComplex.contains('lut3d'));
    h.expectTrue(
      compiled.warnings.any((w) => w.message.contains('identity')),
      '${compiled.warnings}',
    );
  });

  h.test('full grade export chain: adjustment, HSL, curves, lut3d', () {
    final compiled = compileGraph(
      graphWith([fullGrade()]),
      const RenderTarget(640, 360),
    );
    final seq = compiled.filterSequence;
    // exposure, brightness colorbalance, contrast curves, saturation
    // hue, temperature, vignette, 2x huesaturation, curves, lut3d.
    for (final name in [
      'exposure',
      'colorbalance',
      'curves',
      'hue',
      'colortemperature',
      'vignette',
      'huesaturation',
      'lut3d',
    ]) {
      h.expectTrue(seq.contains(name), '$name in $seq');
    }
    h.expectEq(seq.where((n) => n == 'huesaturation').length, 2);
    h.expectTrue(
      compiled.filterComplex.contains('lut3d=file=/luts/own.cube'),
      compiled.filterComplex,
    );
    // Grade sits before fit/pad + final format.
    h.expectTrue(seq.indexOf('lut3d') < seq.lastIndexOf('format'));
  });

  h.test('partial LUT intensity compiles split/blend graph', () {
    final compiled = compileGraph(
      graphWith([fullGrade(lutIntensity: 0.5)]),
      const RenderTarget(640, 360),
    );
    h.expectTrue(
        compiled.filterComplex.contains('split=2'), compiled.filterComplex);
    h.expectTrue(
      compiled.filterComplex.contains('blend=all_mode=normal:all_opacity=0.5'),
      compiled.filterComplex,
    );
    h.expectTrue(compiled.filterComplex.contains('[grade0out]'));
    h.expectTrue(compiled.filterComplex.contains('[vout]'));
  });

  h.test('partial LUT grade before transform feeds the fg chain', () {
    final compiled = compileGraph(
      graphWith([
        fullGrade(lutIntensity: 0.5),
        const TransformNode(scale: 0.9),
      ]),
      const RenderTarget(640, 360),
    );
    h.expectTrue(
      compiled.filterComplex.contains('[grade0out]scale='),
      compiled.filterComplex,
    );
    h.expectTrue(compiled.filterComplex.contains('[bg][fg]overlay='));
  });

  h.test('validation rejects bad LUT intensity', () {
    final report = validateGraph(
      graphWith([fullGrade(lutIntensity: 1.5)]),
    );
    h.expectFalse(report.isValid);
    h.expectTrue(
      report.errors.any((e) => e.message.contains('lutIntensity')),
      '${report.errors}',
    );
  });

  h.test('basic-only grade is a supported shader stage', () {
    final program = buildGpuPreviewProgram(
      graphWith([
        ColourGradeNode(
          adjustment: colour.ColourAdjustment(
            brightness: 20,
            contrast: 10,
            saturation: -20,
          ),
        ),
      ]),
    );
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    h.expectEq(program.stages.single.nodeType, 'colourGrade');
    h.expectClose(program.stages.single.params.brightness, 0.1);
    h.expectClose(program.stages.single.params.contrast, 1.1);
    h.expectClose(program.stages.single.params.saturation, 0.8);
  });

  h.test('advanced grade routes preview to CPU reference', () {
    final program = buildGpuPreviewProgram(graphWith([fullGrade()]));
    h.expectFalse(program.supported);
    h.expectTrue(program.cpuCanHonour);
    final decision = decideGpuFallback(
      program: program,
      shaderLoaded: true,
      hasSourceFrame: true,
      cpuFallbackAvailable: true,
    );
    h.expectEq(decision.path, GpuPreviewPath.cpuReference);
    final noCpu = decideGpuFallback(
      program: program,
      shaderLoaded: true,
      hasSourceFrame: true,
      cpuFallbackAvailable: false,
    );
    h.expectEq(noCpu.path, GpuPreviewPath.unsupported);
  });

  h.test('CPU grade applies HSL/curves and needs LUT data', () {
    final lut = colour.CubeLut.parse(
      'TITLE "swap"\nLUT_3D_SIZE 2\n'
      '0 0 0\n0 0 1\n0 1 0\n0 1 1\n1 0 0\n1 0 1\n1 1 0\n1 1 1\n',
    );
    // Red-dominant pixel, red-band saturation up + master curve up:
    // result must move, and LUT swap (r<->b lattice) flips channels.
    final out = applyColourGradeRgb(0.8, 0.2, 0.2, fullGrade(), lut: lut);
    h.expectTrue(out[2] > out[0], 'LUT swap applied: $out');
    h.expectThrows<StateError>(
      () => applyColourGradeRgb(0.8, 0.2, 0.2, fullGrade()),
      'needs',
    );
  });

  h.test('CPU reference renders advanced grade still frame', () {
    final grade = ColourGradeNode(
      adjustment: colour.ColourAdjustment(exposure: 50),
      curves: colour.CurveSet(
        master: colour.ToneCurve([
          colour.CurvePoint(0, 0),
          colour.CurvePoint(0.5, 0.75),
          colour.CurvePoint(1, 1),
        ]),
      ),
    );
    final program = buildGpuPreviewProgram(graphWith([grade]));
    final frame = renderCpuReference(
      program,
      RgbaImage.solid(8, 8, 64, 64, 64),
      targetWidth: 8,
      targetHeight: 8,
    );
    // 64/255 exposure x2 = 0.5, curve lifts 0.5 -> 0.75 (~191).
    h.expectTrue(frame.pixelAt(4, 4)[0] > 160, '${frame.pixelAt(4, 4)}');
  });
}
