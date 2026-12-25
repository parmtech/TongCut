/// S12 tone curves -> FFmpeg `curves` filter.
///
/// A curve is control points in the unit square, first at x=0, last at
/// x=1, x strictly increasing. The Dart reference interpolation is
/// monotone cubic (PCHIP / Fritsch-Carlson), chosen so the preview model
/// and FFmpeg export (`curves=...:interp=pchip`) use the same family of
/// interpolation; FFmpeg's own pchip implementation may still differ in
/// rounding, and on-device parity is NOT RUN.
library;

import 'common.dart';

class CurvePoint {
  CurvePoint(double x, double y)
      : x = checkRange(x, 0, 1, 'x'),
        y = checkRange(y, 0, 1, 'y');

  final double x;
  final double y;

  @override
  bool operator ==(Object other) =>
      other is CurvePoint && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);

  @override
  String toString() => '(${fmtNum(x)}, ${fmtNum(y)})';
}

class ToneCurve {
  ToneCurve(List<CurvePoint> points) : points = List.unmodifiable(points) {
    if (points.length < 2) {
      throw ArgumentError.value(
        points.length,
        'points',
        'a curve needs at least 2 points',
      );
    }
    if (points.first.x != 0 || points.last.x != 1) {
      throw ArgumentError(
        'curve must start at x=0 and end at x=1, got '
        '${points.first} .. ${points.last}',
      );
    }
    for (var i = 1; i < points.length; i++) {
      if (points[i].x <= points[i - 1].x) {
        throw ArgumentError(
          'curve x values must strictly increase: '
          '${points[i - 1]} then ${points[i]}',
        );
      }
    }
    _slopes = _pchipSlopes(this.points);
  }

  factory ToneCurve.identity() =>
      ToneCurve([CurvePoint(0, 0), CurvePoint(1, 1)]);

  factory ToneCurve.fromJson(List<Object?> json) {
    final points = <CurvePoint>[];
    for (final raw in json) {
      if (raw is! List<Object?> || raw.length != 2) {
        throw const FormatException('curve point must be [x, y]');
      }
      final x = raw[0];
      final y = raw[1];
      if (x is! num || y is! num) {
        throw const FormatException('curve point values must be numbers');
      }
      points.add(CurvePoint(x.toDouble(), y.toDouble()));
    }
    return ToneCurve(points);
  }

  final List<CurvePoint> points;
  late final List<double> _slopes;

  bool get isIdentity => points.every((point) => point.x == point.y);

  /// Monotone-cubic (PCHIP) evaluation, clamped to 0..1 input/output.
  /// Between points this never overshoots the neighbouring y values,
  /// unlike a natural spline, so an S-curve cannot solarise.
  double evaluate(double x) {
    final input = clampDouble(x, 0, 1);
    var i = 0;
    while (i < points.length - 2 && input > points[i + 1].x) {
      i++;
    }
    final p0 = points[i];
    final p1 = points[i + 1];
    final h = p1.x - p0.x;
    final t = (input - p0.x) / h;
    final t2 = t * t;
    final t3 = t2 * t;
    final h00 = 2 * t3 - 3 * t2 + 1;
    final h10 = t3 - 2 * t2 + t;
    final h01 = -2 * t3 + 3 * t2;
    final h11 = t3 - t2;
    final y = h00 * p0.y +
        h10 * h * _slopes[i] +
        h01 * p1.y +
        h11 * h * _slopes[i + 1];
    return clampDouble(y, 0, 1);
  }

  /// Fritsch-Carlson slopes: zero at local extrema, harmonic mean of
  /// secants elsewhere, which is what guarantees monotonicity.
  static List<double> _pchipSlopes(List<CurvePoint> points) {
    final n = points.length;
    final secants = List<double>.generate(
      n - 1,
      (i) => (points[i + 1].y - points[i].y) / (points[i + 1].x - points[i].x),
    );
    final slopes = List<double>.filled(n, 0);
    slopes[0] = secants.first;
    slopes[n - 1] = secants.last;
    for (var i = 1; i < n - 1; i++) {
      final before = secants[i - 1];
      final after = secants[i];
      if (before == 0 || after == 0 || (before < 0) != (after < 0)) {
        slopes[i] = 0;
      } else {
        final hBefore = points[i].x - points[i - 1].x;
        final hAfter = points[i + 1].x - points[i].x;
        final w1 = 2 * hAfter + hBefore;
        final w2 = hAfter + 2 * hBefore;
        slopes[i] = (w1 + w2) / (w1 / before + w2 / after);
      }
    }
    return slopes;
  }

  /// Lerps toward the identity line by [factor] (opacity approximation).
  ToneCurve scaled(double factor) {
    checkRange(factor, 0, 1, 'factor');
    return ToneCurve([
      for (final point in points)
        CurvePoint(point.x, point.x + (point.y - point.x) * factor),
    ]);
  }

  /// FFmpeg point list, e.g. `0/0 0.5/0.6 1/1`.
  String get ffmpegPoints =>
      points.map((p) => '${fmtNum(p.x)}/${fmtNum(p.y)}').join(' ');

  List<List<double>> toJson() => [
        for (final point in points) [point.x, point.y],
      ];

  @override
  bool operator ==(Object other) {
    if (other is! ToneCurve || other.points.length != points.length) {
      return false;
    }
    for (var i = 0; i < points.length; i++) {
      if (other.points[i] != points[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(points);
}

enum CurveChannel {
  master('master'),
  red('red'),
  green('green'),
  blue('blue');

  const CurveChannel(this.ffmpegName);
  final String ffmpegName;
}

/// Master + per-channel curves. Null channel = identity / untouched.
class CurveSet {
  const CurveSet({this.master, this.red, this.green, this.blue});

  factory CurveSet.fromJson(Map<String, Object?> json) {
    ToneCurve? channel(String key) {
      final raw = json[key];
      if (raw == null) return null;
      if (raw is! List<Object?>) {
        throw FormatException('curve "$key" must be a list of points');
      }
      return ToneCurve.fromJson(raw);
    }

    return CurveSet(
      master: channel('master'),
      red: channel('red'),
      green: channel('green'),
      blue: channel('blue'),
    );
  }

  final ToneCurve? master;
  final ToneCurve? red;
  final ToneCurve? green;
  final ToneCurve? blue;

  ToneCurve? operator [](CurveChannel channel) => switch (channel) {
        CurveChannel.master => master,
        CurveChannel.red => red,
        CurveChannel.green => green,
        CurveChannel.blue => blue,
      };

  bool get isIdentity =>
      CurveChannel.values.every((c) => this[c]?.isIdentity ?? true);

  CurveSet scaled(double factor) => CurveSet(
        master: master?.scaled(factor),
        red: red?.scaled(factor),
        green: green?.scaled(factor),
        blue: blue?.scaled(factor),
      );

  Map<String, Object?> toJson() => {
        for (final channel in CurveChannel.values)
          if (this[channel] != null && !this[channel]!.isIdentity)
            channel.name: this[channel]!.toJson(),
      };

  /// A single `curves` filter carrying every non-identity channel, or
  /// null when the whole set is identity.
  String? toFfmpegFilter() {
    final parts = <String>[];
    for (final channel in CurveChannel.values) {
      final curve = this[channel];
      if (curve == null || curve.isIdentity) continue;
      parts.add("${channel.ffmpegName}='${curve.ffmpegPoints}'");
    }
    if (parts.isEmpty) return null;
    return 'curves=${parts.join(':')}:interp=pchip';
  }

  @override
  bool operator ==(Object other) =>
      other is CurveSet &&
      other.master == master &&
      other.red == red &&
      other.green == green &&
      other.blue == blue;

  @override
  int get hashCode => Object.hash(master, red, green, blue);
}
