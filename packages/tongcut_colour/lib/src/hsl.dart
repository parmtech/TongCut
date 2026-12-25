/// S12 HSL per-hue adjustment -> FFmpeg `huesaturation` filters.
///
/// Six hue bands (red/yellow/green/cyan/blue/magenta), each with
/// hue/saturation/lightness sliders in -100..100. FFmpeg mapping is an
/// approximation: `huesaturation` has fixed band boundaries/weights, so
/// its result will differ in detail from a GPU shader with triangular
/// falloff (the pure-Dart [HslAdjustments.applyToRgb] reference below).
/// Preview parity is NOT RUN (needs a device).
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
