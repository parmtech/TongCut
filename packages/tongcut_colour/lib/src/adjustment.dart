/// S12 basic colour adjustment model -> FFmpeg filters.
///
/// Every editor slider is normalised to -100..100 (grain/fade 0..100),
/// 0 = identity, matching CapCut-style panels. The GPL `eq` filter is
/// absent from the pinned LGPL FFmpeg build, so brightness/contrast/
/// saturation compile to `colorbalance`/`curves`/`hue` (J1), the same
/// chain tongcut_render emits. The mapping to FFmpeg is
/// an *approximation* of the GPU preview, not bit-identical: preview
/// parity per tool needs on-device checks (NOT RUN here).
///
/// | slider      | FFmpeg mapping                                             |
/// |-------------|------------------------------------------------------------|
/// | brightness  | `colorbalance` equal values `(v/200)/0.7` (J1 LGPL;      |
/// |             | measured uniform RGB shift `0.698*value`, so the         |
/// |             | effective brightness is v/200, -0.5..0.5)                 |
/// | contrast    | `curves` master line, slope `1+v/100` (0..2)              |
/// | saturation  | `hue=s=1+v/100` (0..2)                                    |
/// | exposure    | `exposure=exposure=v/50` stops (-2..2, filter range -3..3) |
/// | highlights  | master `curves` point at x=0.75, dy=v*0.0015               |
/// | shadows     | master `curves` point at x=0.25, dy=v*0.0015               |
/// | fade        | master `curves` black lift / white drop, max 0.25          |
/// | temperature | `colortemperature=6500-v*35` K (3000..10000), + = warmer   |
/// | tint        | `colorbalance` midtones, + = magenta, - = green            |
/// | sharpness   | `unsharp` luma amount v/50 (-2..2; negative = blur)        |
/// | vignette    | `vignette=angle` 0..PI/2; negative = `mode=backward`       |
/// | grain       | `noise=alls=round(v*0.6):allf=t+u` (temporal uniform)      |
library;

import 'dart:math' as math;

import 'common.dart';

class ColourAdjustment {
  ColourAdjustment({
    double brightness = 0,
    double contrast = 0,
    double saturation = 0,
    double exposure = 0,
    double highlights = 0,
    double shadows = 0,
    double temperature = 0,
    double tint = 0,
    double sharpness = 0,
    double vignette = 0,
    double grain = 0,
    double fade = 0,
  }) : brightness = checkRange(brightness, -100, 100, 'brightness'),
       contrast = checkRange(contrast, -100, 100, 'contrast'),
       saturation = checkRange(saturation, -100, 100, 'saturation'),
       exposure = checkRange(exposure, -100, 100, 'exposure'),
       highlights = checkRange(highlights, -100, 100, 'highlights'),
       shadows = checkRange(shadows, -100, 100, 'shadows'),
       temperature = checkRange(temperature, -100, 100, 'temperature'),
       tint = checkRange(tint, -100, 100, 'tint'),
       sharpness = checkRange(sharpness, -100, 100, 'sharpness'),
       vignette = checkRange(vignette, -100, 100, 'vignette'),
       grain = checkRange(grain, 0, 100, 'grain'),
       fade = checkRange(fade, 0, 100, 'fade');

  factory ColourAdjustment.fromJson(Map<String, Object?> json) {
    double field(String key, [double min = -100]) =>
        jsonDouble(json, key, min, 100, fallback: 0);
    return ColourAdjustment(
      brightness: field('brightness'),
      contrast: field('contrast'),
      saturation: field('saturation'),
      exposure: field('exposure'),
      highlights: field('highlights'),
      shadows: field('shadows'),
      temperature: field('temperature'),
      tint: field('tint'),
      sharpness: field('sharpness'),
      vignette: field('vignette'),
      grain: field('grain', 0),
      fade: field('fade', 0),
    );
  }

  final double brightness;
  final double contrast;
  final double saturation;
  final double exposure;
  final double highlights;
  final double shadows;

  /// + warmer (lower Kelvin target), - cooler.
  final double temperature;

  /// + magenta, - green.
  final double tint;
  final double sharpness;

  /// + darken corners, - lighten corners (reverse vignette).
  final double vignette;
  final double grain;
  final double fade;

  bool get isIdentity =>
      brightness == 0 &&
      contrast == 0 &&
      saturation == 0 &&
      exposure == 0 &&
      highlights == 0 &&
      shadows == 0 &&
      temperature == 0 &&
      tint == 0 &&
      sharpness == 0 &&
      vignette == 0 &&
      grain == 0 &&
      fade == 0;

  /// Lerps every slider toward identity by [factor] (0..1). Used as the
  /// documented adjustment-layer opacity approximation.
  ColourAdjustment scaled(double factor) {
    checkRange(factor, 0, 1, 'factor');
    return ColourAdjustment(
      brightness: brightness * factor,
      contrast: contrast * factor,
      saturation: saturation * factor,
      exposure: exposure * factor,
      highlights: highlights * factor,
      shadows: shadows * factor,
      temperature: temperature * factor,
      tint: tint * factor,
      sharpness: sharpness * factor,
      vignette: vignette * factor,
      grain: grain * factor,
      fade: fade * factor,
    );
  }

  ColourAdjustment copyWith({
    double? brightness,
    double? contrast,
    double? saturation,
    double? exposure,
    double? highlights,
    double? shadows,
    double? temperature,
    double? tint,
    double? sharpness,
    double? vignette,
    double? grain,
    double? fade,
  }) => ColourAdjustment(
    brightness: brightness ?? this.brightness,
    contrast: contrast ?? this.contrast,
    saturation: saturation ?? this.saturation,
    exposure: exposure ?? this.exposure,
    highlights: highlights ?? this.highlights,
    shadows: shadows ?? this.shadows,
    temperature: temperature ?? this.temperature,
    tint: tint ?? this.tint,
    sharpness: sharpness ?? this.sharpness,
    vignette: vignette ?? this.vignette,
    grain: grain ?? this.grain,
    fade: fade ?? this.fade,
  );

  Map<String, Object?> toJson() => {
    'brightness': brightness,
    'contrast': contrast,
    'saturation': saturation,
    'exposure': exposure,
    'highlights': highlights,
    'shadows': shadows,
    'temperature': temperature,
    'tint': tint,
    'sharpness': sharpness,
    'vignette': vignette,
    'grain': grain,
    'fade': fade,
  };

  /// Ordered FFmpeg filters; identity sliders emit nothing, so an
  /// identity adjustment returns an empty list (no-op chain).
  List<String> toFfmpegFilters() {
    final filters = <String>[];

    if (exposure != 0) {
      filters.add('exposure=exposure=${fmtNum(exposure / 50)}');
    }

    if (brightness != 0) {
      final v = fmtNum((brightness / 200 / 0.7).clamp(-1.0, 1.0));
      filters.add(
        'colorbalance=rs=$v:gs=$v:bs=$v:rm=$v:gm=$v:bm=$v'
        ':rh=$v:gh=$v:bh=$v:pl=0',
      );
    }
    if (contrast != 0) {
      filters.add(_contrastCurve(1 + contrast / 100));
    }
    if (saturation != 0) {
      filters.add('hue=h=0:s=${fmtNum(1 + saturation / 100)}');
    }

    if (temperature != 0) {
      final kelvin = clampDouble(6500 - temperature * 35, 1000, 40000);
      filters.add('colortemperature=temperature=${fmtNum(kelvin)}');
    }

    if (tint != 0) {
      // +tint = magenta: pull green down, push red/blue up slightly.
      final t = tint / 100;
      filters.add(
        'colorbalance=rm=${fmtNum(0.25 * t)}'
        ':gm=${fmtNum(-0.5 * t)}'
        ':bm=${fmtNum(0.25 * t)}:pl=1',
      );
    }

    if (highlights != 0 || shadows != 0 || fade != 0) {
      filters.add(_toneCurveFilter());
    }

    if (sharpness != 0) {
      filters.add(
        'unsharp=lx=5:ly=5:la=${fmtNum(sharpness / 50)}:cx=5:cy=5:ca=0',
      );
    }

    if (vignette != 0) {
      final angle = vignette.abs() / 100 * math.pi / 2;
      final mode = vignette < 0 ? ':mode=backward' : '';
      filters.add('vignette=angle=${fmtNum(angle)}$mode');
    }

    if (grain != 0) {
      filters.add('noise=alls=${(grain * 0.6).round()}:allf=t+u');
    }

    return filters;
  }

  /// Contrast as a `curves` master line `y = 0.5 + (x - 0.5) * c`
  /// sampled at collinear points (pchip stays on the line). Mirrors
  /// tongcut_render's LGPL colour chain.
  String _contrastCurve(double c) {
    String pt(double x, double y) => '${fmtNum(x)}/${fmtNum(y)}';
    final points = <String>[];
    if (c <= 0) {
      points.addAll([pt(0, 0.5), pt(0.5, 0.5), pt(1, 0.5)]);
    } else if (c < 1) {
      for (var i = 0; i <= 8; i++) {
        final x = i / 8;
        points.add(pt(x, 0.5 + (x - 0.5) * c));
      }
    } else {
      final x0 = (c - 1) / (2 * c);
      final x1 = (c + 1) / (2 * c);
      points.add(pt(0, 0));
      points.add(pt(x0, 0));
      for (var i = 1; i < 8; i++) {
        final x = x0 + (x1 - x0) * i / 8;
        points.add(pt(x, 0.5 + (x - 0.5) * c));
      }
      points.add(pt(x1, 1));
      points.add(pt(1, 1));
    }
    return "curves=master='${points.join(' ')}':interp=pchip";
  }

  /// One master curve combining fade + shadows + highlights so the three
  /// sliders compose instead of stacking three `curves` filters.
  /// Y values are forced non-decreasing so extreme combinations cannot
  /// produce an inverting curve FFmpeg would render as solarisation.
  String _toneCurveFilter() {
    final lift = fade / 100 * 0.25;
    final rawY = <double>[
      lift,
      0.25 + shadows * 0.0015,
      0.5,
      0.75 + highlights * 0.0015,
      1 - lift,
    ];
    final xs = [0.0, 0.25, 0.5, 0.75, 1.0];
    var floor = 0.0;
    final points = <String>[];
    for (var i = 0; i < xs.length; i++) {
      final y = clampDouble(math.max(rawY[i], floor), 0, 1);
      floor = y;
      points.add('${fmtNum(xs[i])}/${fmtNum(y)}');
    }
    return "curves=master='${points.join(' ')}':interp=pchip";
  }

  /// Comma-joined filter chain, or `null` when identity (caller should
  /// emit no `-vf` at all rather than an empty one).
  String? toFilterChain() {
    final filters = toFfmpegFilters();
    return filters.isEmpty ? null : filters.join(',');
  }

  @override
  bool operator ==(Object other) =>
      other is ColourAdjustment &&
      other.brightness == brightness &&
      other.contrast == contrast &&
      other.saturation == saturation &&
      other.exposure == exposure &&
      other.highlights == highlights &&
      other.shadows == shadows &&
      other.temperature == temperature &&
      other.tint == tint &&
      other.sharpness == sharpness &&
      other.vignette == vignette &&
      other.grain == grain &&
      other.fade == fade;

  @override
  int get hashCode => Object.hash(
    brightness,
    contrast,
    saturation,
    exposure,
    highlights,
    shadows,
    temperature,
    tint,
    sharpness,
    vignette,
    grain,
    fade,
  );
}
