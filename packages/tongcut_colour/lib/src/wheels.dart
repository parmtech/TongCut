/// S12 colour wheels (lift/gamma/gain) -> FFmpeg `colorbalance`.
///
/// Each wheel is a position in the unit disc (x = red<->cyan axis,
/// y = up toward green in editor UI coordinates, i.e. +y is toward
/// green... see [ColourWheel.rgbOffsets]) plus a luminance slider
/// -1..1. Mapping is an approximation: `colorbalance` shadows/
/// midtones/highlights bands are fixed, while a GPU lift/gamma/gain
/// shader applies offset/power/gain per channel. Parity NOT RUN.
library;

import 'dart:math' as math;

import 'common.dart';

class ColourWheel {
  ColourWheel({
    double x = 0,
    double y = 0,
    double luminance = 0,
  })  : x = checkRange(x, -1, 1, 'x'),
        y = checkRange(y, -1, 1, 'y'),
        luminance = checkRange(luminance, -1, 1, 'luminance') {
    if (x * x + y * y > 1.000001) {
      throw ArgumentError('wheel position ($x, $y) is outside the unit disc');
    }
  }

  factory ColourWheel.fromJson(Map<String, Object?> json) => ColourWheel(
        x: jsonDouble(json, 'x', -1, 1, fallback: 0),
        y: jsonDouble(json, 'y', -1, 1, fallback: 0),
        luminance: jsonDouble(json, 'luminance', -1, 1, fallback: 0),
      );

  /// Horizontal position: +x pushes red, -x pushes cyan.
  final double x;

  /// Vertical position: +y pushes green, -y pushes magenta.
  final double y;

  /// Band brightness slider, -1..1.
  final double luminance;

  bool get isIdentity => x == 0 && y == 0 && luminance == 0;

  ColourWheel scaled(double factor) => ColourWheel(
        x: x * factor,
        y: y * factor,
        luminance: luminance * factor,
      );

  /// Per-channel offsets in -1..1 for `colorbalance`.
  ///
  /// Channel directions on the wheel: red at 0 degrees, green at 120,
  /// blue at 240 (standard colour-wheel layout, +y up). Each offset is
  /// the dot product of the wheel position with the channel direction,
  /// scaled by 0.5, plus luminance*0.5 on every channel; clamped so the
  /// result always fits `colorbalance`'s -1..1 option range.
  ({double r, double g, double b}) get rgbOffsets {
    double channel(double degrees) {
      final radians = degrees * math.pi / 180;
      final dot = x * math.cos(radians) + y * math.sin(radians);
      return clampDouble(dot * 0.5 + luminance * 0.5, -1, 1);
    }

    return (r: channel(0), g: channel(120), b: channel(240));
  }

  Map<String, Object?> toJson() => {'x': x, 'y': y, 'luminance': luminance};

  @override
  bool operator ==(Object other) =>
      other is ColourWheel &&
      other.x == x &&
      other.y == y &&
      other.luminance == luminance;

  @override
  int get hashCode => Object.hash(x, y, luminance);
}

/// Lift (shadows), gamma (midtones) and gain (highlights) wheels.
class ColourWheels {
  ColourWheels({
    ColourWheel? lift,
    ColourWheel? gamma,
    ColourWheel? gain,
    this.preserveLightness = true,
  })  : lift = lift ?? ColourWheel(),
        gamma = gamma ?? ColourWheel(),
        gain = gain ?? ColourWheel();

  factory ColourWheels.fromJson(Map<String, Object?> json) {
    ColourWheel wheel(String key) {
      final raw = json[key];
      if (raw == null) return ColourWheel();
      if (raw is! Map<String, Object?>) {
        throw FormatException('wheel "$key" must be an object');
      }
      return ColourWheel.fromJson(raw);
    }

    final preserve = json['preserveLightness'];
    if (preserve != null && preserve is! bool) {
      throw const FormatException('preserveLightness must be a bool');
    }
    return ColourWheels(
      lift: wheel('lift'),
      gamma: wheel('gamma'),
      gain: wheel('gain'),
      preserveLightness: preserve as bool? ?? true,
    );
  }

  final ColourWheel lift;
  final ColourWheel gamma;
  final ColourWheel gain;
  final bool preserveLightness;

  bool get isIdentity => lift.isIdentity && gamma.isIdentity && gain.isIdentity;

  ColourWheels scaled(double factor) {
    checkRange(factor, 0, 1, 'factor');
    return ColourWheels(
      lift: lift.scaled(factor),
      gamma: gamma.scaled(factor),
      gain: gain.scaled(factor),
      preserveLightness: preserveLightness,
    );
  }

  Map<String, Object?> toJson() => {
        if (!lift.isIdentity) 'lift': lift.toJson(),
        if (!gamma.isIdentity) 'gamma': gamma.toJson(),
        if (!gain.isIdentity) 'gain': gain.toJson(),
        'preserveLightness': preserveLightness,
      };

  /// One `colorbalance` filter (shadows=lift, midtones=gamma,
  /// highlights=gain), or null when identity.
  String? toFfmpegFilter() {
    if (isIdentity) return null;
    final shadows = lift.rgbOffsets;
    final midtones = gamma.rgbOffsets;
    final highlights = gain.rgbOffsets;
    return 'colorbalance='
        'rs=${fmtNum(shadows.r)}:gs=${fmtNum(shadows.g)}'
        ':bs=${fmtNum(shadows.b)}'
        ':rm=${fmtNum(midtones.r)}:gm=${fmtNum(midtones.g)}'
        ':bm=${fmtNum(midtones.b)}'
        ':rh=${fmtNum(highlights.r)}:gh=${fmtNum(highlights.g)}'
        ':bh=${fmtNum(highlights.b)}'
        ':pl=${preserveLightness ? 1 : 0}';
  }

  @override
  bool operator ==(Object other) =>
      other is ColourWheels &&
      other.lift == lift &&
      other.gamma == gamma &&
      other.gain == gain &&
      other.preserveLightness == preserveLightness;

  @override
  int get hashCode => Object.hash(lift, gamma, gain, preserveLightness);
}
