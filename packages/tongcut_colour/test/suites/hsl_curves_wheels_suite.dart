import 'package:tongcut_colour/tongcut_colour.dart';

import '../harness.dart';

void runHslCurvesWheelsSuite(Harness h) {
  h.test('hsl identity emits nothing', () {
    h.expectTrue(HslAdjustments().isIdentity);
    h.expectEq(HslAdjustments().toFfmpegFilters().length, 0);
  });

  h.test('hsl per-band huesaturation mapping', () {
    final hsl = HslAdjustments({
      HueBand.red: HslBandAdjustment(hue: 50, saturation: -50, lightness: 25),
      HueBand.blue: HslBandAdjustment(saturation: 100),
    });
    h.expectListEq(hsl.toFfmpegFilters(), [
      'huesaturation=colors=r:hue=90:saturation=-0.5:intensity=0.25',
      'huesaturation=colors=b:hue=0:saturation=1:intensity=0',
    ]);
  });

  h.test('rgb<->hsl round trip primaries and grey', () {
    for (final colour in [
      const RgbColor(255, 0, 0),
      const RgbColor(0, 255, 0),
      const RgbColor(0, 0, 255),
      const RgbColor(128, 128, 128),
      const RgbColor(12, 200, 99),
    ]) {
      final back = hslToRgb(rgbToHsl(colour));
      h.expectClose(back.r.toDouble(), colour.r.toDouble(), 1);
      h.expectClose(back.g.toDouble(), colour.g.toDouble(), 1);
      h.expectClose(back.b.toDouble(), colour.b.toDouble(), 1);
    }
    h.expectClose(rgbToHsl(const RgbColor(255, 0, 0)).hue, 0);
    h.expectClose(rgbToHsl(const RgbColor(0, 255, 0)).hue, 120);
  });

  h.test('hsl reference: desaturating reds greys pure red only', () {
    final hsl = HslAdjustments({
      HueBand.red: HslBandAdjustment(saturation: -100),
    });
    final red = hsl.applyToRgb(const RgbColor(255, 0, 0));
    h.expectEq(red.r, red.g);
    h.expectEq(red.g, red.b);
    // Pure green is 120 degrees away: untouched.
    h.expectEq(
        hsl.applyToRgb(const RgbColor(0, 255, 0)), const RgbColor(0, 255, 0));
  });

  h.test('hsl reference: hue shift rotates red toward yellow', () {
    final hsl = HslAdjustments({
      HueBand.red: HslBandAdjustment(hue: 33.3333), // ~+60 degrees
    });
    final shifted = hsl.applyToRgb(const RgbColor(255, 0, 0));
    h.expectTrue(shifted.g > 200, 'expected yellowish, got $shifted');
    h.expectEq(shifted.b, 0);
  });

  h.test('hsl json round trip drops identity bands', () {
    final hsl = HslAdjustments({
      HueBand.cyan: HslBandAdjustment(lightness: -40),
      HueBand.red: HslBandAdjustment(),
    });
    final json = hsl.toJson();
    h.expectFalse(json.containsKey('red'));
    h.expectEq(HslAdjustments.fromJson(json)[HueBand.cyan].lightness, -40.0);
  });

  h.test('curve validation', () {
    h.expectThrows<ArgumentError>(() => ToneCurve([CurvePoint(0, 0)]));
    h.expectThrows<ArgumentError>(
      () => ToneCurve([CurvePoint(0.1, 0), CurvePoint(1, 1)]),
      'x=0',
    );
    h.expectThrows<ArgumentError>(
      () => ToneCurve(
        [
          CurvePoint(0, 0),
          CurvePoint(0.5, 0.5),
          CurvePoint(0.5, 0.6),
          CurvePoint(1, 1)
        ],
      ),
      'strictly increase',
    );
    h.expectThrows<ArgumentError>(() => CurvePoint(0, 1.2));
  });

  h.test('identity curve evaluates to input', () {
    final curve = ToneCurve.identity();
    for (final x in [0.0, 0.25, 0.5, 0.9, 1.0]) {
      h.expectClose(curve.evaluate(x), x, 1e-9);
    }
    h.expectTrue(curve.isIdentity);
  });

  h.test('pchip passes through points and stays monotone', () {
    final curve = ToneCurve([
      CurvePoint(0, 0),
      CurvePoint(0.25, 0.1),
      CurvePoint(0.5, 0.5),
      CurvePoint(0.75, 0.9),
      CurvePoint(1, 1),
    ]);
    for (final point in curve.points) {
      h.expectClose(curve.evaluate(point.x), point.y, 1e-9);
    }
    var previous = -1.0;
    for (var i = 0; i <= 100; i++) {
      final y = curve.evaluate(i / 100);
      h.expectTrue(y >= previous - 1e-9, 'not monotone at ${i / 100}');
      h.expectTrue(y >= 0 && y <= 1);
      previous = y;
    }
    // S-curve pulls shadows down and highlights up.
    h.expectTrue(curve.evaluate(0.25) < 0.25);
    h.expectTrue(curve.evaluate(0.75) > 0.75);
  });

  h.test('pchip does not overshoot a plateau', () {
    final curve = ToneCurve([
      CurvePoint(0, 0),
      CurvePoint(0.4, 0.8),
      CurvePoint(0.6, 0.8),
      CurvePoint(1, 1),
    ]);
    for (var i = 40; i <= 60; i++) {
      h.expectClose(curve.evaluate(i / 100), 0.8, 1e-9);
    }
  });

  h.test('curve set ffmpeg filter and identity omission', () {
    final set = CurveSet(
      master:
          ToneCurve([CurvePoint(0, 0), CurvePoint(0.5, 0.6), CurvePoint(1, 1)]),
      red: ToneCurve.identity(),
      blue: ToneCurve([CurvePoint(0, 0.1), CurvePoint(1, 0.9)]),
    );
    h.expectEq(
      set.toFfmpegFilter(),
      "curves=master='0/0 0.5/0.6 1/1':blue='0/0.1 1/0.9':interp=pchip",
    );
    h.expectEq(const CurveSet().toFfmpegFilter(), null);
  });

  h.test('curve scaled and json round trip', () {
    final set = CurveSet(
      master:
          ToneCurve([CurvePoint(0, 0), CurvePoint(0.5, 1), CurvePoint(1, 1)]),
    );
    h.expectClose(set.scaled(0.5).master!.evaluate(0.5), 0.75, 1e-9);
    h.expectEq(CurveSet.fromJson(set.toJson()), set);
  });

  h.test('wheel validation rejects outside unit disc', () {
    h.expectThrows<ArgumentError>(() => ColourWheel(x: 0.9, y: 0.9));
    h.expectThrows<ArgumentError>(() => ColourWheel(luminance: 2));
  });

  h.test('wheel offsets: red push, luminance, clamp', () {
    final red = ColourWheel(x: 1).rgbOffsets;
    h.expectClose(red.r, 0.5);
    h.expectClose(red.g, -0.25, 1e-9);
    h.expectClose(red.b, -0.25, 1e-9);
    final bright = ColourWheel(luminance: 1).rgbOffsets;
    h.expectClose(bright.r, 0.5);
    h.expectClose(bright.g, 0.5);
    final extreme = ColourWheel(x: 1, luminance: 1).rgbOffsets;
    h.expectTrue(extreme.r <= 1);
  });

  h.test('wheels colorbalance mapping lift/gamma/gain', () {
    h.expectEq(ColourWheels().toFfmpegFilter(), null);
    final wheels = ColourWheels(
      lift: ColourWheel(x: 1),
      gain: ColourWheel(luminance: -1),
    );
    h.expectEq(
      wheels.toFfmpegFilter(),
      'colorbalance=rs=0.5:gs=-0.25:bs=-0.25'
      ':rm=0:gm=0:bm=0'
      ':rh=-0.5:gh=-0.5:bh=-0.5:pl=1',
    );
  });

  h.test('wheels json round trip', () {
    final wheels = ColourWheels(
      gamma: ColourWheel(x: 0.3, y: -0.4, luminance: 0.2),
      preserveLightness: false,
    );
    h.expectEq(ColourWheels.fromJson(wheels.toJson()), wheels);
  });

  h.test('hsl ffmpeg model: known huesaturation values (slice A)', () {
    // FFmpeg 9.1 measured (RGB): red band hue slider 50
    // (= huesaturation hue=90) on pure red -> (84,232,0).
    final hue = HslAdjustments({
      HueBand.red: HslBandAdjustment(hue: 50),
    }).applyFfmpegModel(1, 0, 0);
    h.expectClose(hue[0], 84 / 255, 1.5 / 255);
    h.expectClose(hue[1], 232 / 255, 1.5 / 255);
    h.expectClose(hue[2], 0, 1.5 / 255);
    // Saturation -100 on pure red -> grey at avg (84,84,84).
    final sat = HslAdjustments({
      HueBand.red: HslBandAdjustment(saturation: -100),
    }).applyFfmpegModel(1, 0, 0);
    for (final v in sat) {
      h.expectClose(v, 84 / 255, 1.5 / 255);
    }
    // Orange (hue 30) is half-weighted in the red band:
    // saturation -100 -> halfway to grey (191,128,63).
    final orange = HslAdjustments({
      HueBand.red: HslBandAdjustment(saturation: -100),
    }).applyFfmpegModel(1, 128 / 255, 0);
    h.expectClose(orange[0], 191 / 255, 2 / 255);
    h.expectClose(orange[1], 128 / 255, 2 / 255);
    h.expectClose(orange[2], 63 / 255, 2 / 255);
    // Grey is untouched by any band (chroma weight 0).
    final grey = HslAdjustments({
      HueBand.red: HslBandAdjustment(
        hue: 50,
        saturation: 100,
        lightness: 50,
      ),
    }).applyFfmpegModel(128 / 255, 128 / 255, 128 / 255);
    for (final v in grey) {
      h.expectClose(v, 128 / 255, 1e-9);
    }
    // Identity returns the input exactly.
    final identity = HslAdjustments().applyFfmpegModel(0.2, 0.5, 0.9);
    h.expectListEq(identity, [0.2, 0.5, 0.9]);
  });
}
