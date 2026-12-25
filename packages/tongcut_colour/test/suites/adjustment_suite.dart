import 'package:tongcut_colour/tongcut_colour.dart';

import '../harness.dart';

void runAdjustmentSuite(Harness h) {
  h.test('identity adjustment emits no filters', () {
    final adjustment = ColourAdjustment();
    h.expectTrue(adjustment.isIdentity);
    h.expectEq(adjustment.toFfmpegFilters().length, 0);
    h.expectEq(adjustment.toFilterChain(), null);
  });

  h.test('eq mapping brightness/contrast/saturation', () {
    final filters = ColourAdjustment(
      brightness: 20,
      contrast: -10,
      saturation: 50,
    ).toFfmpegFilters();
    h.expectListEq(filters, ['eq=brightness=0.1:contrast=0.9:saturation=1.5']);
  });

  h.test('exposure maps to stops', () {
    h.expectListEq(
      ColourAdjustment(exposure: 50).toFfmpegFilters(),
      ['exposure=exposure=1'],
    );
    h.expectListEq(
      ColourAdjustment(exposure: -100).toFfmpegFilters(),
      ['exposure=exposure=-2'],
    );
  });

  h.test('temperature warmer lowers kelvin, cooler raises it', () {
    h.expectListEq(
      ColourAdjustment(temperature: 100).toFfmpegFilters(),
      ['colortemperature=temperature=3000'],
    );
    h.expectListEq(
      ColourAdjustment(temperature: -100).toFfmpegFilters(),
      ['colortemperature=temperature=10000'],
    );
  });

  h.test('tint magenta pulls green down', () {
    h.expectListEq(
      ColourAdjustment(tint: 100).toFfmpegFilters(),
      ['colorbalance=rm=0.25:gm=-0.5:bm=0.25:pl=1'],
    );
    h.expectListEq(
      ColourAdjustment(tint: -100).toFfmpegFilters(),
      ['colorbalance=rm=-0.25:gm=0.5:bm=-0.25:pl=1'],
    );
  });

  h.test('shadows/highlights/fade compose into one master curve', () {
    final filters = ColourAdjustment(
      shadows: 100,
      highlights: -100,
      fade: 100,
    ).toFfmpegFilters();
    h.expectEq(filters.length, 1);
    // fade lift 0.25; shadows 0.25+0.15=0.4; mid 0.5;
    // highlights 0.75-0.15=0.6; white 0.75.
    h.expectEq(
      filters.single,
      "curves=master='0/0.25 0.25/0.4 0.5/0.5 0.75/0.6 1/0.75':interp=pchip",
    );
  });

  h.test('tone curve y forced non-decreasing at extremes', () {
    // fade 100 lifts black to 0.25 while shadows -100 wants 0.1 at
    // x=0.25: output must not invert.
    final filter =
        ColourAdjustment(shadows: -100, fade: 100).toFfmpegFilters().single;
    h.expectTrue(filter.contains('0/0.25 0.25/0.25'), filter);
  });

  h.test('sharpness, vignette, grain mappings', () {
    h.expectListEq(
      ColourAdjustment(sharpness: 50).toFfmpegFilters(),
      ['unsharp=lx=5:ly=5:la=1:cx=5:cy=5:ca=0'],
    );
    h.expectListEq(
      ColourAdjustment(sharpness: -100).toFfmpegFilters(),
      ['unsharp=lx=5:ly=5:la=-2:cx=5:cy=5:ca=0'],
    );
    final vignette = ColourAdjustment(vignette: 50).toFfmpegFilters().single;
    h.expectEq(vignette, 'vignette=angle=0.7854');
    final reverse = ColourAdjustment(vignette: -50).toFfmpegFilters().single;
    h.expectEq(reverse, 'vignette=angle=0.7854:mode=backward');
    h.expectListEq(
      ColourAdjustment(grain: 50).toFfmpegFilters(),
      ['noise=alls=30:allf=t+u'],
    );
  });

  h.test('full adjustment filter order is stable', () {
    final chain = ColourAdjustment(
      brightness: 10,
      exposure: 10,
      temperature: 10,
      tint: 10,
      shadows: 10,
      sharpness: 10,
      vignette: 10,
      grain: 10,
    ).toFilterChain()!;
    final names = chain.split(',').map((f) => f.split('=').first).toList();
    h.expectListEq(names, [
      'exposure',
      'eq',
      'colortemperature',
      'colorbalance',
      'curves',
      'unsharp',
      'vignette',
      'noise',
    ]);
  });

  h.test('range validation rejects out-of-range sliders', () {
    h.expectThrows<ArgumentError>(() => ColourAdjustment(brightness: 101));
    h.expectThrows<ArgumentError>(() => ColourAdjustment(grain: -1));
    h.expectThrows<ArgumentError>(() => ColourAdjustment(fade: 100.1));
    h.expectThrows<ArgumentError>(
      () => ColourAdjustment(contrast: double.nan),
    );
  });

  h.test('scaled lerps toward identity', () {
    final scaled = ColourAdjustment(brightness: 80, grain: 40).scaled(0.5);
    h.expectEq(scaled.brightness, 40.0);
    h.expectEq(scaled.grain, 20.0);
    h.expectThrows<ArgumentError>(
      () => ColourAdjustment().scaled(1.5),
    );
  });

  h.test('json round trip', () {
    final original = ColourAdjustment(
      brightness: 5,
      saturation: -20,
      temperature: 30,
      fade: 10,
    );
    final restored = ColourAdjustment.fromJson(original.toJson());
    h.expectEq(restored, original);
    h.expectThrows<FormatException>(
      () => ColourAdjustment.fromJson({'brightness': 'high'}),
    );
  });

  h.test('fmtNum trims and normalises -0', () {
    h.expectEq(fmtNum(0), '0');
    h.expectEq(fmtNum(-0.00001), '0');
    h.expectEq(fmtNum(1.5000), '1.5');
    h.expectEq(fmtNum(0.785398), '0.7854');
  });

  h.test('escapeFilterValue escapes graph specials', () {
    h.expectEq(
      escapeFilterValue(r'C:\luts\my lut:final.cube'),
      r'C\:\\luts\\my lut\:final.cube',
    );
  });
}
