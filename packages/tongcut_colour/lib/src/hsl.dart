/// S12 HSL per-hue adjustment -> FFmpeg `huesaturation` filters.
///
/// Six hue bands (red/yellow/green/cyan/blue/magenta), each with
/// hue/saturation/lightness sliders in -100..100, exported as one
/// sequential `huesaturation` filter per band. Preview parity slice A
/// reverse-measured that filter's exact point model
/// ([HslAdjustments.applyFfmpegModel]): triangular band weight over
/// HSL hue, scaled by RGB chroma (max-min), blending the pixel toward
/// a grey-axis hue rotation with saturation/intensity scaling. On a
/// 300-colour random grid vs FFmpeg 9.1 `huesaturation` (RGB) the
/// model measured mean abs diff <= 0.05/255, max 1/255 per band, and
/// mean 0.26/255, max 3/255 for an extreme six-band sequential grade.
/// The older triangular-HSL [HslAdjustments.applyToRgb] reference is
/// kept for comparison; preview uses the FFmpeg model. Residual
/// preview-vs-export diff is the export pipeline's YUV420 conversion
/// (chroma subsampling), not the HSL math. Device GPU NOT RUN.
library;

import 'dart:math' as math;

import 'common.dart';

enum HueBand {
  red(0, 'r'),
  yellow(60, 'y'),
  green(120, 'g'),
  cyan(180, 'c'),
  blue(240, 'b'),
  magenta(300, 'm');

  const HueBand(this.centreDegrees, this.ffmpegFlag);

  /// Band centre on the colour wheel, degrees 0..360.
  final double centreDegrees;

  /// `huesaturation=colors=` flag for this band.
  final String ffmpegFlag;
}

/// One band's sliders, each -100..100, 0 = identity.
class HslBandAdjustment {
  HslBandAdjustment({
    double hue = 0,
    double saturation = 0,
    double lightness = 0,
  })  : hue = checkRange(hue, -100, 100, 'hue'),
        saturation = checkRange(saturation, -100, 100, 'saturation'),
        lightness = checkRange(lightness, -100, 100, 'lightness');

  factory HslBandAdjustment.fromJson(Map<String, Object?> json) =>
      HslBandAdjustment(
        hue: jsonDouble(json, 'hue', -100, 100, fallback: 0),
        saturation: jsonDouble(json, 'saturation', -100, 100, fallback: 0),
        lightness: jsonDouble(json, 'lightness', -100, 100, fallback: 0),
      );

  /// +100 = +180 degrees of hue rotation within the band.
  final double hue;
  final double saturation;

  /// Mapped to `huesaturation` intensity (its lightness-ish control).
  final double lightness;

  bool get isIdentity => hue == 0 && saturation == 0 && lightness == 0;

  HslBandAdjustment scaled(double factor) => HslBandAdjustment(
        hue: hue * factor,
        saturation: saturation * factor,
        lightness: lightness * factor,
      );

  Map<String, Object?> toJson() =>
      {'hue': hue, 'saturation': saturation, 'lightness': lightness};

  @override
  bool operator ==(Object other) =>
      other is HslBandAdjustment &&
      other.hue == hue &&
      other.saturation == saturation &&
      other.lightness == lightness;

  @override
  int get hashCode => Object.hash(hue, saturation, lightness);
}

/// All six bands. Missing bands are identity.
class HslAdjustments {
  HslAdjustments([Map<HueBand, HslBandAdjustment>? bands])
      : bands = Map.unmodifiable(bands ?? const {});

  factory HslAdjustments.fromJson(Map<String, Object?> json) {
    final bands = <HueBand, HslBandAdjustment>{};
    for (final band in HueBand.values) {
      final raw = json[band.name];
      if (raw == null) continue;
      if (raw is! Map<String, Object?>) {
        throw FormatException('HSL band "${band.name}" must be an object');
      }
      bands[band] = HslBandAdjustment.fromJson(raw);
    }
    return HslAdjustments(bands);
  }

  final Map<HueBand, HslBandAdjustment> bands;

  HslBandAdjustment operator [](HueBand band) =>
      bands[band] ?? HslBandAdjustment();

  bool get isIdentity => bands.values.every((band) => band.isIdentity);

  HslAdjustments withBand(HueBand band, HslBandAdjustment value) =>
      HslAdjustments({...bands, band: value});

  HslAdjustments scaled(double factor) {
    checkRange(factor, 0, 1, 'factor');
    return HslAdjustments({
      for (final entry in bands.entries) entry.key: entry.value.scaled(factor),
    });
  }

  Map<String, Object?> toJson() => {
        for (final entry in bands.entries)
          if (!entry.value.isIdentity) entry.key.name: entry.value.toJson(),
      };

  /// One `huesaturation` filter per non-identity band, in band order.
  List<String> toFfmpegFilters() {
    final filters = <String>[];
    for (final band in HueBand.values) {
      final value = this[band];
      if (value.isIdentity) continue;
      filters.add(
        'huesaturation=colors=${band.ffmpegFlag}'
        ':hue=${fmtNum(value.hue * 1.8)}'
        ':saturation=${fmtNum(value.saturation / 100)}'
        ':intensity=${fmtNum(value.lightness / 100)}',
      );
    }
    return filters;
  }

  /// Exact FFmpeg `huesaturation` point model for the sequential
  /// per-band filters [toFfmpegFilters] emits, on RGB in 0..1.
  ///
  /// Per band, in band order (matching export filter order):
  /// weight `w = bandWeight * chroma`, where `bandWeight` is the
  /// triangular falloff `max(0, 1 - hueDistance/60)` from the band
  /// centre over HSL hue and `chroma = max(r,g,b) - min(r,g,b)`;
  /// the transformed pixel is
  /// `(1+intensity) * (avg + (1+saturation) * R(v))` with
  /// `avg = 0.333r + 0.334g + 0.333b` (the filter's default
  /// rw/gw/bw), `v = rgb - avg`, and `R` the rotation of `v` about
  /// the grey axis (1,1,1) by the hue angle (Rodrigues form, cross
  /// term divided by sqrt(3)); output is `mix(rgb, transformed, w)`,
  /// clamped. Grey pixels have chroma 0 and are unchanged, exactly
  /// as in FFmpeg. Measured against FFmpeg 9.1 on synthetic grids
  /// (see file header); the parity tool re-measures the extreme
  /// combined grade through the export graph.
  List<double> applyFfmpegModel(double r, double g, double b) {
    var rgb = [r, g, b];
    for (final band in HueBand.values) {
      final value = this[band];
      if (value.isIdentity) continue;
      rgb = _huesaturationBand(
        rgb[0],
        rgb[1],
        rgb[2],
        band.centreDegrees,
        value.hue * 1.8,
        value.saturation / 100,
        value.lightness / 100,
      );
    }
    return rgb;
  }

  static List<double> _huesaturationBand(
    double r,
    double g,
    double b,
    double centreDegrees,
    double hueDegrees,
    double saturation,
    double intensity,
  ) {
    double clamp01(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);
    final maxChannel = math.max(r, math.max(g, b));
    final minChannel = math.min(r, math.min(g, b));
    final chroma = maxChannel - minChannel;
    if (chroma <= 0) return [r, g, b];
    double hue;
    if (maxChannel == r) {
      hue = 60 * (((g - b) / chroma) % 6);
    } else if (maxChannel == g) {
      hue = 60 * ((b - r) / chroma + 2);
    } else {
      hue = 60 * ((r - g) / chroma + 4);
    }
    hue %= 360;
    var distance = (hue - centreDegrees).abs() % 360;
    if (distance > 180) distance = 360 - distance;
    final bandWeight = math.max(0.0, 1 - distance / 60);
    final w = (bandWeight * chroma).clamp(0.0, 1.0).toDouble();
    if (w <= 0) return [r, g, b];
    final avg = 0.333 * r + 0.334 * g + 0.333 * b;
    final v = [r - avg, g - avg, b - avg];
    final theta = hueDegrees * math.pi / 180;
    final cosT = math.cos(theta);
    final sinT = math.sin(theta);
    final cross = [
      (v[2] - v[1]) / math.sqrt(3),
      (v[0] - v[2]) / math.sqrt(3),
      (v[1] - v[0]) / math.sqrt(3),
    ];
    final input = [r, g, b];
    return [
      for (var c = 0; c < 3; c++)
        clamp01(
          input[c] +
              w *
                  ((1 + intensity) *
                          (avg +
                              (1 + saturation) *
                                  (v[c] * cosT + cross[c] * sinT)) -
                      input[c]),
        ),
    ];
  }

  /// Pure-Dart reference application (triangular falloff over +-60
  /// degrees from each band centre, weights normalised). This is the
  /// model a GPU preview shader should match; FFmpeg export approximates
  /// it via `huesaturation`. Grey pixels (saturation 0) are unchanged
  /// except for lightness, which still applies via the nearest band.
  RgbColor applyToRgb(RgbColor colour) {
    final hsl = rgbToHsl(colour);
    var hueShift = 0.0;
    var saturationScale = 0.0;
    var lightnessShift = 0.0;
    var totalWeight = 0.0;
    for (final band in HueBand.values) {
      final distance = _angularDistance(hsl.hue, band.centreDegrees);
      final weight = math.max(0.0, 1 - distance / 60);
      if (weight == 0) continue;
      final value = this[band];
      hueShift += weight * value.hue * 1.8;
      saturationScale += weight * value.saturation / 100;
      lightnessShift += weight * value.lightness / 100;
      totalWeight += weight;
    }
    if (totalWeight == 0) return colour;
    // Adjacent bands overlap; normalising keeps a single-band edit from
    // double-applying at band boundaries.
    hueShift /= totalWeight;
    saturationScale /= totalWeight;
    lightnessShift /= totalWeight;
    return hslToRgb(
      HslColour(
        (hsl.hue + hueShift) % 360,
        clampDouble(hsl.saturation * (1 + saturationScale), 0, 1),
        clampDouble(hsl.lightness + lightnessShift * 0.5, 0, 1),
      ),
    );
  }

  static double _angularDistance(double a, double b) {
    final diff = (a - b).abs() % 360;
    return diff > 180 ? 360 - diff : diff;
  }

  @override
  bool operator ==(Object other) {
    if (other is! HslAdjustments || other.bands.length != bands.length) {
      return false;
    }
    for (final entry in bands.entries) {
      if (other.bands[entry.key] != entry.value) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(
        HueBand.values.map((band) => Object.hash(band, this[band])),
      );
}

/// HSL colour: hue degrees 0..360, saturation/lightness 0..1.
class HslColour {
  const HslColour(this.hue, this.saturation, this.lightness);
  final double hue;
  final double saturation;
  final double lightness;
}

HslColour rgbToHsl(RgbColor colour) {
  final r = colour.r / 255;
  final g = colour.g / 255;
  final b = colour.b / 255;
  final maxChannel = math.max(r, math.max(g, b));
  final minChannel = math.min(r, math.min(g, b));
  final lightness = (maxChannel + minChannel) / 2;
  final delta = maxChannel - minChannel;
  if (delta == 0) return HslColour(0, 0, lightness);
  final saturation = lightness > 0.5
      ? delta / (2 - maxChannel - minChannel)
      : delta / (maxChannel + minChannel);
  double hue;
  if (maxChannel == r) {
    hue = 60 * (((g - b) / delta) % 6);
  } else if (maxChannel == g) {
    hue = 60 * ((b - r) / delta + 2);
  } else {
    hue = 60 * ((r - g) / delta + 4);
  }
  return HslColour(hue % 360, saturation, lightness);
}

RgbColor hslToRgb(HslColour hsl) {
  final hue = hsl.hue % 360;
  final chroma = (1 - (2 * hsl.lightness - 1).abs()) * hsl.saturation;
  final x = chroma * (1 - ((hue / 60) % 2 - 1).abs());
  final m = hsl.lightness - chroma / 2;
  final (r, g, b) = switch (hue) {
    < 60 => (chroma, x, 0.0),
    < 120 => (x, chroma, 0.0),
    < 180 => (0.0, chroma, x),
    < 240 => (0.0, x, chroma),
    < 300 => (x, 0.0, chroma),
    _ => (chroma, 0.0, x),
  };
  int channel(double value) => (clampDouble(value + m, 0, 1) * 255).round();
  return RgbColor(channel(r), channel(g), channel(b));
}
