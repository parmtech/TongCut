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

  h.test('advanced grade bakes into live shader LUT; missing LUT refuses', () {
    // No parsed .cube supplied: refuse, never ungraded.
    final missing = buildGpuPreviewProgram(graphWith([fullGrade()]));
    h.expectFalse(missing.supported);
    h.expectFalse(missing.cpuCanHonour);
    h.expectTrue(
      missing.unsupportedReasons.join(' ').contains('LUT'),
      '${missing.unsupportedReasons}',
    );
    final lut = colour.CubeLut.parse(
      'TITLE "swap"\nLUT_3D_SIZE 2\n'
      '0 0 0\n0 0 1\n0 1 0\n0 1 1\n1 0 0\n1 0 1\n1 1 0\n1 1 1\n',
    );
    final program = buildGpuPreviewProgram(
      graphWith([fullGrade()]),
      lutsByPath: {'/luts/own.cube': lut},
    );
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    h.expectTrue(program.preLut != null);
    final decision = decideGpuFallback(
      program: program,
      shaderLoaded: true,
      hasSourceFrame: true,
      cpuFallbackAvailable: true,
    );
    h.expectEq(decision.path, GpuPreviewPath.gpuShader);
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

  h.test('wheels ride the grade node: JSON, identity, filter order', () {
    final wheels = colour.ColourWheels(
      lift: colour.ColourWheel(x: 1),
      gamma: colour.ColourWheel(y: 0.5, luminance: 0.2),
      gain: colour.ColourWheel(x: -0.5),
      preserveLightness: false,
    );
    final grade = ColourGradeNode(wheels: wheels);
    h.expectFalse(grade.isIdentity);
    h.expectTrue(grade.hasAdvanced);
    final restored = ColourGradeNode.fromJson(grade.toJson());
    h.expectEq(restored, grade);
    // Pre-wheels JSON (no wheels key) still parses as identity,
    // and identity wheels are omitted so old hashes hold.
    h.expectTrue(ColourGradeNode.fromJson(const {}).wheels.isIdentity);
    h.expectFalse(ColourGradeNode().toJson().containsKey('wheels'));
    // One colorbalance, shadows=lift / midtones=gamma /
    // highlights=gain, after curves and before the LUT.
    final withCurveAndLut = ColourGradeNode(
      curves: colour.CurveSet(
        master: colour.ToneCurve([
          colour.CurvePoint(0, 0),
          colour.CurvePoint(0.5, 0.6),
          colour.CurvePoint(1, 1),
        ]),
      ),
      wheels: wheels,
      lutPath: '/luts/own.cube',
    );
    final filters = withCurveAndLut.toFfmpegFilters();
    final curveAt = filters.indexWhere((f) => f.startsWith('curves='));
    final wheelAt = filters.indexWhere((f) => f.startsWith('colorbalance='));
    final lutAt = filters.indexWhere((f) => f.startsWith('lut3d='));
    h.expectTrue(
        curveAt >= 0 && wheelAt > curveAt && lutAt > wheelAt, '$filters');
    h.expectTrue(
      filters[wheelAt].contains('rs=0.5') && filters[wheelAt].contains('pl=0'),
      filters[wheelAt],
    );
    // includeLut:false drops the LUT for adjustment fragments.
    h.expectFalse(
      withCurveAndLut
          .toFfmpegFilters(includeLut: false)
          .any((f) => f.startsWith('lut3d=')),
    );
    // scaledBy lerps wheels toward identity.
    h.expectTrue(grade.scaledBy(0).wheels.isIdentity);
    h.expectClose(grade.scaledBy(0.5).wheels.lift.x, 0.5);
    h.expectThrows<ArgumentError>(() => grade.scaledBy(1.5));
  });

  h.test('CPU wheels push bands selectively', () {
    final liftRed = colour.ColourWheels(
      lift: colour.ColourWheel(x: 1),
      preserveLightness: false,
    );
    // Dark pixel: lift (shadows) pushes red up, green/blue down.
    final dark = applyColourWheelsRgb(0.12, 0.06, 0.03, liftRed);
    h.expectTrue(dark[0] > 0.3, '$dark');
    h.expectTrue(dark[1] < 0.06, '$dark');
    // Bright pixel: lift leaves highlights alone.
    final bright = applyColourWheelsRgb(0.9, 0.85, 0.8, liftRed);
    h.expectClose(bright[0], 0.9, 0.01);
    // Gain pushes highlights, leaves shadows.
    final gainRed = colour.ColourWheels(
      gain: colour.ColourWheel(x: 1),
      preserveLightness: false,
    );
    h.expectTrue(applyColourWheelsRgb(0.9, 0.85, 0.8, gainRed)[0] > 0.95);
    h.expectClose(applyColourWheelsRgb(0.1, 0.08, 0.06, gainRed)[0], 0.1, 0.01);
    // Luminance slider lifts its band on every channel.
    final liftUp = colour.ColourWheels(
      lift: colour.ColourWheel(luminance: 1),
      preserveLightness: false,
    );
    final lifted = applyColourWheelsRgb(0.1, 0.1, 0.1, liftUp);
    h.expectTrue(lifted.every((c) => c > 0.25), '$lifted');
    // Identity is exact.
    h.expectListEq(
      applyColourWheelsRgb(0.2, 0.4, 0.6, colour.ColourWheels()),
      [0.2, 0.4, 0.6],
    );
  });

  h.test('wheels-only grade bakes into live shader LUT', () {
    final program = buildGpuPreviewProgram(
      graphWith([
        ColourGradeNode(
          wheels: colour.ColourWheels(lift: colour.ColourWheel(x: 0.8)),
        ),
      ]),
    );
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    h.expectTrue(program.preLut != null);
  });

  h.test('adjustment layer preview stage mixes by opacity', () {
    final layerGrade = ColourGradeNode(
      adjustment: colour.ColourAdjustment(exposure: 50),
    );
    final program = buildGpuPreviewProgram(
      graphWith([]),
      effects: ShaderPreviewEffects(
        adjustmentLayers: [
          AdjustmentLayerPreview(grade: layerGrade, opacity: 0.5),
        ],
      ),
    );
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    h.expectTrue(program.postLut != null);
    h.expectTrue(program.wholeFrame != null && program.wholeFrame!.isActive);
    final stage = program.stages.single;
    h.expectEq(stage.nodeType, 'adjustmentLayer');
    h.expectFalse(stage.beforeTransform);
    h.expectClose(stage.gradeOpacity, 0.5);
    // Solid 64 grey: exposure x2 = 128 graded, opacity 0.5 mix
    // over 64 -> ~96.
    final frame = renderCpuReference(
      program,
      RgbaImage.solid(8, 8, 64, 64, 64),
      targetWidth: 8,
      targetHeight: 8,
    );
    final pixel = frame.pixelAt(4, 4);
    h.expectTrue(pixel[0] > 84 && pixel[0] < 108, '$pixel');
    // Full opacity reaches the graded value.
    final full = buildGpuPreviewProgram(
      graphWith([]),
      effects: ShaderPreviewEffects(
        adjustmentLayers: [AdjustmentLayerPreview(grade: layerGrade)],
      ),
    );
    final fullFrame = renderCpuReference(
      full,
      RgbaImage.solid(8, 8, 64, 64, 64),
      targetWidth: 8,
      targetHeight: 8,
    );
    h.expectTrue(
        fullFrame.pixelAt(4, 4)[0] > 116, '${fullFrame.pixelAt(4, 4)}');
  });

  h.test('adjustment grain carried; unreadable / missing LUT refuse', () {
    final grain = buildGpuPreviewProgram(
      graphWith([]),
      effects: ShaderPreviewEffects(
        adjustmentLayers: [
          AdjustmentLayerPreview(
            grade: ColourGradeNode(
              adjustment: colour.ColourAdjustment(grain: 40),
            ),
          ),
        ],
      ),
    );
    h.expectTrue(grain.supported, '${grain.unsupportedReasons}');
    h.expectTrue(grain.postGrainAmplitude > 0);
    h.expectTrue(grain.warnings.join(' ').contains('grain'));
    final unreadable = buildGpuPreviewProgram(
      graphWith([]),
      effects: const ShaderPreviewEffects(adjustmentUnreadable: true),
    );
    h.expectFalse(unreadable.supported);
    h.expectFalse(unreadable.cpuCanHonour);
    final conflict = buildGpuPreviewProgram(
      graphWith([
        ColourGradeNode(lutPath: '/luts/a.cube', lutName: 'A'),
      ]),
      effects: ShaderPreviewEffects(
        adjustmentLayers: [
          AdjustmentLayerPreview(
            grade: ColourGradeNode(lutPath: '/luts/b.cube', lutName: 'B'),
          ),
        ],
      ),
    );
    h.expectFalse(conflict.supported, '${conflict.unsupportedReasons}');
    // Different LUTs supplied for clip and layer: both bake.
    final bothSupplied = buildGpuPreviewProgram(
      graphWith([
        ColourGradeNode(lutPath: '/luts/a.cube', lutName: 'A'),
      ]),
      effects: ShaderPreviewEffects(
        adjustmentLayers: [
          AdjustmentLayerPreview(
            grade: ColourGradeNode(lutPath: '/luts/b.cube', lutName: 'B'),
          ),
        ],
      ),
      lutsByPath: {
        '/luts/a.cube': colour.CubeLut.parse(
          'LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n'
          '0 0 1\n1 0 1\n0 1 1\n1 1 1\n',
        ),
        '/luts/b.cube': colour.CubeLut.parse(
          'LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n'
          '0 0 1\n1 0 1\n0 1 1\n1 1 1\n',
        ),
      },
    );
    h.expectTrue(bothSupplied.supported, '${bothSupplied.unsupportedReasons}');
    h.expectTrue(bothSupplied.preLut != null && bothSupplied.postLut != null);
    // Same LUT on clip and layer, not supplied: refuses.
    final sameLut = buildGpuPreviewProgram(
      graphWith([
        ColourGradeNode(lutPath: '/luts/a.cube', lutName: 'A'),
      ]),
      effects: ShaderPreviewEffects(
        adjustmentLayers: [
          AdjustmentLayerPreview(
            grade: ColourGradeNode(lutPath: '/luts/a.cube', lutName: 'A'),
          ),
        ],
      ),
    );
    h.expectFalse(sameLut.supported, '${sameLut.unsupportedReasons}');
  });
}
