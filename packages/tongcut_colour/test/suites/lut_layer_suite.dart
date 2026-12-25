import 'dart:io';

import 'package:tongcut_colour/tongcut_colour.dart';

import '../harness.dart';

const _identity2 = '''
# comment
TITLE "identity2"
LUT_3D_SIZE 2
DOMAIN_MIN 0.0 0.0 0.0
DOMAIN_MAX 1.0 1.0 1.0
0.0 0.0 0.0
1.0 0.0 0.0
0.0 1.0 0.0
1.0 1.0 0.0
0.0 0.0 1.0
1.0 0.0 1.0
0.0 1.0 1.0
1.0 1.0 1.0
''';

void runLutLayerSuite(Harness h) {
  h.test('cube fixture file parses and is identity', () {
    final file = File('test/fixtures/identity2.cube');
    h.expectTrue(file.existsSync(), 'run tests from package root');
    final lut = CubeLut.parse(file.readAsStringSync());
    h.expectEq(lut.title, 'identity2');
    h.expectEq(lut.size, 2);
    h.expectEq(lut.entries.length, 8);
    h.expectTrue(lut.isIdentity());
    h.expectEq(lut.warnings.length, 0);
  });

  h.test('cube trilinear sample identity and midpoint', () {
    final lut = CubeLut.parse(_identity2);
    final sample = lut.sampleTrilinear(0.25, 0.5, 0.75);
    h.expectClose(sample.r, 0.25, 1e-9);
    h.expectClose(sample.g, 0.5, 1e-9);
    h.expectClose(sample.b, 0.75, 1e-9);
    // Out-of-domain input clamps to the lattice.
    h.expectClose(lut.sampleTrilinear(2, -1, 0.5).r, 1, 1e-9);
    h.expectClose(lut.sampleTrilinear(2, -1, 0.5).g, 0, 1e-9);
  });

  h.test('cube red varies fastest (entry order)', () {
    final lut = CubeLut.parse(_identity2);
    h.expectEq(lut.entries[1], const LutEntry(1, 0, 0));
    h.expectEq(lut.entries[2], const LutEntry(0, 1, 0));
    h.expectEq(lut.entries[4], const LutEntry(0, 0, 1));
  });

  h.test('cube errors are honest with line numbers', () {
    h.expectThrows<CubeLutFormatException>(
      () => CubeLut.parse('LUT_3D_SIZE 2\n0 0 0\n'),
      'needs 8 rows, got 1',
    );
    h.expectThrows<CubeLutFormatException>(
      () => CubeLut.parse('0 0 0\n'),
      'line 1',
    );
    h.expectThrows<CubeLutFormatException>(
      () => CubeLut.parse('LUT_1D_SIZE 4\n'),
      '1D LUTs',
    );
    h.expectThrows<CubeLutFormatException>(
      () => CubeLut.parse('LUT_3D_SIZE 2\nLUT_3D_SIZE 2\n'),
      'duplicate',
    );
    h.expectThrows<CubeLutFormatException>(
      () => CubeLut.parse('WAT 3\n'),
      'unknown keyword',
    );
    h.expectThrows<CubeLutFormatException>(
      () => CubeLut.parse('LUT_3D_SIZE 2\n0 0\n'),
      'exactly 3 values',
    );
    h.expectThrows<CubeLutFormatException>(
      () => CubeLut.parse('LUT_3D_SIZE 2\n0 0 x\n'),
      'non-numeric',
    );
    h.expectThrows<CubeLutFormatException>(
      () => CubeLut.parse('TITLE unquoted\nLUT_3D_SIZE 2\n'),
      'quoted',
    );
    h.expectThrows<CubeLutFormatException>(
      () => CubeLut.parse('LUT_3D_SIZE 1\n0 0 0\n'),
      'out of supported range',
    );
    h.expectThrows<CubeLutFormatException>(
      () => CubeLut.parse('# nothing here\n'),
      'missing LUT_3D_SIZE',
    );
  });

  h.test('cube out-of-range values warn, not fail', () {
    final cut = _identity2.lastIndexOf('1.0 1.0 1.0');
    final source = '${_identity2.substring(0, cut)}1.2 1.0 -0.1\n';
    final lut = CubeLut.parse(source);
    h.expectEq(lut.warnings.length, 1);
    h.expectTrue(lut.warnings.single.contains('outside 0..1'));
    h.expectFalse(lut.isIdentity());
  });

  h.test('cube legacy input range and domain validation', () {
    final lut = CubeLut.parse(
      'LUT_3D_SIZE 2\nLUT_3D_INPUT_RANGE 0 1\n'
      '${List.filled(8, '0 0 0').join('\n')}\n',
    );
    h.expectEq(lut.domainMax, const LutEntry(1, 1, 1));
    h.expectThrows<CubeLutFormatException>(
      () => CubeLut.parse(
        'LUT_3D_SIZE 2\nDOMAIN_MIN 0.5 0 0\nDOMAIN_MAX 0.5 1 1\n'
        '${List.filled(8, '0 0 0').join('\n')}\n',
      ),
      'DOMAIN_MAX must exceed',
    );
  });

  h.test('lut3d filter args escape path, interp modes', () {
    h.expectEq(
      CubeLut.ffmpegFilterForPath('/tmp/my lut:1.cube'),
      r' lut3d=file=/tmp/my lut\:1.cube:interp=tetrahedral'.trim(),
    );
    h.expectEq(
      CubeLut.ffmpegFilterForPath(
        'a.cube',
        interpolation: LutInterpolation.trilinear,
      ),
      'lut3d=file=a.cube:interp=trilinear',
    );
    h.expectThrows<ArgumentError>(() => CubeLut.ffmpegFilterForPath(''));
  });

  h.test('lut intensity graph: full, zero, partial', () {
    h.expectEq(
      CubeLut.ffmpegGraphWithIntensity(
        inputLabel: '0:v',
        outputLabel: 'out',
        path: 'a.cube',
        intensity: 1,
      ),
      '[0:v]lut3d=file=a.cube:interp=tetrahedral[out]',
    );
    h.expectEq(
      CubeLut.ffmpegGraphWithIntensity(
        inputLabel: '0:v',
        outputLabel: 'out',
        path: 'a.cube',
        intensity: 0,
      ),
      '[0:v]null[out]',
    );
    final partial = CubeLut.ffmpegGraphWithIntensity(
      inputLabel: '0:v',
      outputLabel: 'out',
      path: 'a.cube',
      intensity: 0.6,
    );
    h.expectTrue(partial.contains('split=2'));
    h.expectTrue(partial.contains('blend=all_mode=normal:all_opacity=0.6'));
  });

  AdjustmentLayer layer({
    bool enabled = true,
    double opacity = 1,
    String? lutPath,
    Mask? mask,
  }) =>
      AdjustmentLayer(
        id: 'grade1',
        start: const Duration(seconds: 2),
        end: const Duration(seconds: 5),
        enabled: enabled,
        opacity: opacity,
        adjustment: ColourAdjustment(brightness: 20),
        lutPath: lutPath,
        mask: mask,
      );

  h.test('adjustment layer plan gates filters to its time range', () {
    final plan = layer().buildPlan();
    h.expectListEq(plan.filters, [
      'colorbalance=rs=0.1429:gs=0.1429:bs=0.1429:rm=0.1429:gm=0.1429'
          ':bm=0.1429:rh=0.1429:gh=0.1429:bh=0.1429:pl=0'
          ":enable='between(t,2,5)'",
    ]);
    h.expectEq(plan.warnings.length, 0);
  });

  h.test('disabled / zero-opacity / identity layers are empty', () {
    h.expectTrue(layer(enabled: false).buildPlan().isEmpty);
    h.expectTrue(layer(opacity: 0).buildPlan().isEmpty);
    final identity = AdjustmentLayer(
      id: 'x',
      start: Duration.zero,
      end: const Duration(seconds: 1),
    );
    h.expectTrue(identity.buildPlan().isEmpty);
  });

  h.test('layer opacity scales tools and warns', () {
    final plan = layer(opacity: 0.5).buildPlan();
    h.expectTrue(plan.filters.single.contains('rs=0.0714'));
    h.expectTrue(plan.warnings.any((w) => w.contains('approximated')));
  });

  h.test('layer LUT warns about timeline support', () {
    final plan = layer(lutPath: 'look.cube').buildPlan();
    h.expectTrue(
      plan.filters.any((f) => f.startsWith('lut3d=file=look.cube')),
    );
    h.expectTrue(
      plan.warnings.any((w) => w.contains('no timeline enable')),
    );
  });

  h.test('masked layer warns plain chain is unmasked', () {
    final plan = layer(mask: CircleMask()).buildPlan();
    h.expectTrue(plan.warnings.any((w) => w.contains('unmasked')));
    h.expectTrue(plan.warnings.any((w) => w.contains('geq')));
  });

  h.test('layer validation and json round trip', () {
    h.expectThrows<ArgumentError>(
      () => AdjustmentLayer(
        id: '',
        start: Duration.zero,
        end: const Duration(seconds: 1),
      ),
    );
    h.expectThrows<ArgumentError>(
      () => AdjustmentLayer(
        id: 'x',
        start: const Duration(seconds: 2),
        end: const Duration(seconds: 2),
      ),
    );
    final original = AdjustmentLayer(
      id: 'a',
      name: 'Warm',
      start: const Duration(milliseconds: 500),
      end: const Duration(seconds: 3),
      opacity: 0.8,
      adjustment: ColourAdjustment(temperature: 40),
      hsl: HslAdjustments({
        HueBand.red: HslBandAdjustment(saturation: 10),
      }),
      curves: CurveSet(
        master: ToneCurve([CurvePoint(0, 0), CurvePoint(1, 0.9)]),
      ),
      wheels: ColourWheels(lift: ColourWheel(x: 0.2)),
      lutPath: 'look.cube',
      lutIntensity: 0.7,
      mask: RectMask(cornerRadius: 0.05),
    );
    h.expectEq(AdjustmentLayer.fromJson(original.toJson()), original);
  });

  h.test('stack activeAt, duplicate ids, merged plan', () {
    final stack = AdjustmentStack([
      layer(),
      AdjustmentLayer(
        id: 'grade2',
        start: const Duration(seconds: 4),
        end: const Duration(seconds: 9),
        adjustment: ColourAdjustment(saturation: 10),
      ),
    ]);
    h.expectEq(stack.activeAt(const Duration(seconds: 3)).length, 1);
    h.expectEq(stack.activeAt(const Duration(seconds: 4)).length, 2);
    h.expectEq(stack.activeAt(const Duration(seconds: 9)).length, 0);
    h.expectEq(stack.buildPlan().filters.length, 2);
    h.expectThrows<ArgumentError>(
      () => AdjustmentStack([layer(), layer()]),
      'duplicate',
    );
    h.expectEq(
      AdjustmentStack.fromJson(stack.toJson()).layers.length,
      2,
    );
  });
}
