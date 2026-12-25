/// Speed curves: variable playback speed over a clip, with exact
/// source-time <-> timeline-time mapping by numerical integration.
library;

import 'dart:math' as math;

/// How speed is interpolated between two control points.
enum SpeedInterpolation {
  /// Straight line between points (classic ramp).
  linear,

  /// Smoothstep blend: zero slope at every control point, monotonic
  /// between them, never overshoots the neighbouring speeds.
  smooth,
}

/// One control point on a [SpeedCurve].
///
/// [position] is normalised source position (`0` = clip source start,
/// `1` = source end). [speed] is the playback multiplier at that point
/// (`1.0` = normal, `0.5` = half speed, `2.0` = double), limited to the
/// editor range `0.1x`-`100x` from the blueprint.
class SpeedPoint {
  const SpeedPoint(this.position, this.speed);

  factory SpeedPoint.checked(double position, double speed) {
    if (!position.isFinite || position < 0 || position > 1) {
      throw ArgumentError.value(
        position,
        'position',
        'must be finite and in [0, 1]',
      );
    }
    if (!speed.isFinite || speed < SpeedCurve.minSpeed) {
      throw ArgumentError.value(
        speed,
        'speed',
        'must be finite and >= ${SpeedCurve.minSpeed}',
      );
    }
    if (speed > SpeedCurve.maxSpeed) {
      throw ArgumentError.value(
        speed,
        'speed',
        'must be <= ${SpeedCurve.maxSpeed}',
      );
    }
    return SpeedPoint(position, speed);
  }

  factory SpeedPoint.fromJson(Map<String, Object?> json) {
    final position = json['position'];
    final speed = json['speed'];
    if (position is! num || speed is! num) {
      throw FormatException(
        'speed point needs numeric position and speed, got $json',
      );
    }
    return SpeedPoint.checked(position.toDouble(), speed.toDouble());
  }

  final double position;
  final double speed;

  Map<String, Object?> toJson() => <String, Object?>{
    'position': position,
    'speed': speed,
  };

  @override
  bool operator ==(Object other) =>
      other is SpeedPoint && other.position == position && other.speed == speed;

  @override
  int get hashCode => Object.hash(position, speed);

  @override
  String toString() => 'SpeedPoint($position, ${speed}x)';
}

/// A speed curve over one clip.
///
/// Semantics (important): the curve is a function of *source* position.
/// Timeline time is the integral of `ds / speed(s)` over source time, so
/// a slow section stretches on the timeline and a fast section compresses.
/// [sourceToTimeline] evaluates that integral (adaptive Simpson, split at
/// control points so kinks stay exact); [timelineToSource] inverts it by
/// bisection — the mapping is strictly increasing because speed > 0
/// everywhere, so the inverse always exists and round-trips.
///
/// Points need not cover `[0, 1]`: outside the outermost points the speed
/// holds flat at the nearest point's speed.
class SpeedCurve {
  SpeedCurve(
    List<SpeedPoint> points, {
    this.interpolation = SpeedInterpolation.smooth,
  }) : points = List<SpeedPoint>.unmodifiable(_validated(points));

  factory SpeedCurve.constant(double speed) =>
      SpeedCurve(<SpeedPoint>[SpeedPoint.checked(0, speed)]);

  factory SpeedCurve.fromJson(Map<String, Object?> json) {
    final rawPoints = json['points'];
    if (rawPoints is! List) {
      throw const FormatException('speed curve needs a points list');
    }
    final points = <SpeedPoint>[];
    for (final raw in rawPoints) {
      if (raw is! Map) {
        throw FormatException('speed point must be an object, got $raw');
      }
      points.add(
        SpeedPoint.fromJson(
          raw.map((key, value) => MapEntry(key.toString(), value)),
        ),
      );
    }
    final rawInterpolation = json['interpolation'];
    final interpolation = SpeedInterpolation.values.firstWhere(
      (value) => value.name == rawInterpolation,
      orElse: () => throw FormatException(
        'unknown speed interpolation: $rawInterpolation',
      ),
    );
    return SpeedCurve(points, interpolation: interpolation);
  }

  static const double minSpeed = 0.1;
  static const double maxSpeed = 100;

  final List<SpeedPoint> points;
  final SpeedInterpolation interpolation;

  static List<SpeedPoint> _validated(List<SpeedPoint> points) {
    if (points.isEmpty) {
      throw ArgumentError('speed curve needs at least one point');
    }
    final sorted = List<SpeedPoint>.of(points)
      ..sort((a, b) => a.position.compareTo(b.position));
    for (var i = 0; i < sorted.length; i++) {
      // Re-validate: const SpeedPoint construction bypasses checked().
      SpeedPoint.checked(sorted[i].position, sorted[i].speed);
      if (i > 0 && sorted[i].position == sorted[i - 1].position) {
        throw ArgumentError(
          'duplicate speed point position ${sorted[i].position}',
        );
      }
    }
    return sorted;
  }

  bool get isConstant =>
      points.every((point) => point.speed == points.first.speed);

  double get minPointSpeed =>
      points.map((point) => point.speed).reduce(math.min);

  double get maxPointSpeed =>
      points.map((point) => point.speed).reduce(math.max);

  /// Playback speed at normalised source position [u] (clamped).
  double speedAt(double u) {
    if (!u.isFinite) {
      throw ArgumentError.value(u, 'u', 'position must be finite');
    }
    final x = u.clamp(0.0, 1.0);
    if (points.length == 1 || x <= points.first.position) {
      return points.first.speed;
    }
    if (x >= points.last.position) return points.last.speed;
    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i];
      final b = points[i + 1];
      if (x >= a.position && x <= b.position) {
        final local = (x - a.position) / (b.position - a.position);
        final blend = switch (interpolation) {
          SpeedInterpolation.linear => local,
          SpeedInterpolation.smooth => local * local * (3 - 2 * local),
        };
        return a.speed + (b.speed - a.speed) * blend;
      }
    }
    return points.last.speed;
  }

  /// Playback speed at [sourceSeconds] into a source of
  /// [sourceDurationSeconds].
  double speedAtSourceTime(double sourceSeconds, double sourceDurationSeconds) {
    _checkDuration(sourceDurationSeconds);
    return speedAt(sourceSeconds / sourceDurationSeconds);
  }

  static void _checkDuration(double sourceDurationSeconds) {
    if (!sourceDurationSeconds.isFinite || sourceDurationSeconds <= 0) {
      throw ArgumentError.value(
        sourceDurationSeconds,
        'sourceDurationSeconds',
        'must be finite and > 0',
      );
    }
  }

  double _integrateReciprocal(double from, double to) {
    // Adaptive Simpson on 1/speed(u); called per control-point segment so
    // interpolation kinks never sit inside an integration interval.
    double f(double u) => 1 / speedAt(u);
    double simpson(double a, double b, double fa, double fm, double fb) =>
        (b - a) / 6 * (fa + 4 * fm + fb);

    double recurse(
      double a,
      double b,
      double fa,
      double fm,
      double fb,
      double whole,
      double epsilon,
      int depth,
    ) {
      final m = (a + b) / 2;
      final leftMid = (a + m) / 2;
      final rightMid = (m + b) / 2;
      final flm = f(leftMid);
      final frm = f(rightMid);
      final left = simpson(a, m, fa, flm, fm);
      final right = simpson(m, b, fm, frm, fb);
      final delta = left + right - whole;
      if (depth <= 0 || delta.abs() <= 15 * epsilon) {
        return left + right + delta / 15;
      }
      return recurse(a, m, fa, flm, fm, left, epsilon / 2, depth - 1) +
          recurse(m, b, fm, frm, fb, right, epsilon / 2, depth - 1);
    }

    final mid = (from + to) / 2;
    final fa = f(from);
    final fm = f(mid);
    final fb = f(to);
    return recurse(
      from,
      to,
      fa,
      fm,
      fb,
      simpson(from, to, fa, fm, fb),
      1e-11,
      20,
    );
  }

  /// Normalised timeline length of the source span `[0, u]`:
  /// `integral_0^u dv / speed(v)`. Multiply by source duration for seconds.
  double _timelineFraction(double u) {
    final x = u.clamp(0.0, 1.0);
    if (x == 0) return 0;
    final breaks = <double>[
      0,
      for (final point in points)
        if (point.position > 0 && point.position < x) point.position,
      x,
    ];
    var total = 0.0;
    for (var i = 0; i < breaks.length - 1; i++) {
      total += _integrateReciprocal(breaks[i], breaks[i + 1]);
    }
    return total;
  }

  /// Timeline duration (seconds) of a clip whose source span is
  /// [sourceDurationSeconds] under this curve.
  double timelineDuration(double sourceDurationSeconds) {
    _checkDuration(sourceDurationSeconds);
    return sourceDurationSeconds * _timelineFraction(1);
  }

  /// Effective average speed: source duration / timeline duration.
  double averageSpeed(double sourceDurationSeconds) =>
      sourceDurationSeconds / timelineDuration(sourceDurationSeconds);

  /// Maps a source time to its timeline time (both seconds, clip-local).
  /// Inputs outside the clip are clamped to the clip ends.
  double sourceToTimeline(double sourceSeconds, double sourceDurationSeconds) {
    _checkDuration(sourceDurationSeconds);
    if (!sourceSeconds.isFinite) {
      throw ArgumentError.value(
        sourceSeconds,
        'sourceSeconds',
        'must be finite',
      );
    }
    final u = (sourceSeconds / sourceDurationSeconds).clamp(0.0, 1.0);
    return sourceDurationSeconds * _timelineFraction(u);
  }

  /// Inverse of [sourceToTimeline]: which source frame shows at
  /// [timelineSeconds] on the timeline. Bisection on the strictly
  /// increasing mapping; inputs outside the clip are clamped.
  double timelineToSource(
    double timelineSeconds,
    double sourceDurationSeconds,
  ) {
    _checkDuration(sourceDurationSeconds);
    if (!timelineSeconds.isFinite) {
      throw ArgumentError.value(
        timelineSeconds,
        'timelineSeconds',
        'must be finite',
      );
    }
    final total = timelineDuration(sourceDurationSeconds);
    final target = timelineSeconds.clamp(0.0, total);
    if (target == 0) return 0;
    if (target == total) return sourceDurationSeconds;
    var low = 0.0;
    var high = 1.0;
    for (var i = 0; i < 60; i++) {
      final mid = (low + high) / 2;
      final mapped = sourceDurationSeconds * _timelineFraction(mid);
      if ((mapped - target).abs() < 1e-9) {
        return mid * sourceDurationSeconds;
      }
      if (mapped < target) {
        low = mid;
      } else {
        high = mid;
      }
    }
    return (low + high) / 2 * sourceDurationSeconds;
  }

  /// Speed at a timeline instant (what the preview engine needs to pick
  /// the next frame / resample audio pitch).
  double speedAtTimelineTime(
    double timelineSeconds,
    double sourceDurationSeconds,
  ) => speedAtSourceTime(
    timelineToSource(timelineSeconds, sourceDurationSeconds),
    sourceDurationSeconds,
  );

  /// Returns a copy with [point] inserted (replacing any point at the
  /// same position, which is how dragging a point onto another behaves).
  SpeedCurve withPoint(SpeedPoint point) {
    SpeedPoint.checked(point.position, point.speed);
    return SpeedCurve(<SpeedPoint>[
      for (final existing in points)
        if (existing.position != point.position) existing,
      point,
    ], interpolation: interpolation);
  }

  /// Returns a copy without the point at [position]. Refuses to remove
  /// the last remaining point.
  SpeedCurve withoutPoint(double position) {
    final kept = points.where((point) => point.position != position).toList();
    if (kept.isEmpty) {
      throw ArgumentError('cannot remove the last speed point');
    }
    return SpeedCurve(kept, interpolation: interpolation);
  }

  SpeedCurve copyWith({SpeedInterpolation? interpolation}) =>
      SpeedCurve(points, interpolation: interpolation ?? this.interpolation);

  Map<String, Object?> toJson() => <String, Object?>{
    'points': points.map((point) => point.toJson()).toList(),
    'interpolation': interpolation.name,
  };

  @override
  bool operator ==(Object other) =>
      other is SpeedCurve &&
      other.interpolation == interpolation &&
      other.points.length == points.length &&
      List.generate(
        points.length,
        (i) => points[i] == other.points[i],
      ).every((equal) => equal);

  @override
  int get hashCode => Object.hash(interpolation, Object.hashAll(points));

  @override
  String toString() => 'SpeedCurve($points, $interpolation)';
}

/// Own speed-curve presets (generic editor shapes, original parameters).
class SpeedCurvePreset {
  const SpeedCurvePreset({
    required this.id,
    required this.name,
    required this.curve,
    required this.description,
  });

  final String id;
  final String name;
  final SpeedCurve curve;
  final String description;
}

final List<SpeedCurvePreset> speedCurvePresets = <SpeedCurvePreset>[
  SpeedCurvePreset(
    id: 'normal',
    name: 'Normal',
    curve: SpeedCurve.constant(1),
    description: 'No speed change.',
  ),
  SpeedCurvePreset(
    id: 'gentle-slow',
    name: 'Gentle Slow',
    curve: SpeedCurve.constant(0.5),
    description: 'Constant half speed.',
  ),
  SpeedCurvePreset(
    id: 'deep-slow',
    name: 'Deep Slow',
    curve: SpeedCurve.constant(0.25),
    description:
        'Constant quarter speed; pair with optical flow (S14) '
        'for smooth slow motion.',
  ),
  SpeedCurvePreset(
    id: 'fast-forward',
    name: 'Fast Forward',
    curve: SpeedCurve.constant(2),
    description: 'Constant double speed.',
  ),
  SpeedCurvePreset(
    id: 'ramp-up',
    name: 'Ramp Up',
    curve: SpeedCurve(const <SpeedPoint>[SpeedPoint(0, 0.5), SpeedPoint(1, 3)]),
    description: 'Starts slow, accelerates to 3x by the end.',
  ),
  SpeedCurvePreset(
    id: 'ramp-down',
    name: 'Ramp Down',
    curve: SpeedCurve(const <SpeedPoint>[SpeedPoint(0, 3), SpeedPoint(1, 0.5)]),
    description: 'Starts fast, settles into slow motion.',
  ),
  SpeedCurvePreset(
    id: 'hero-middle',
    name: 'Hero Middle',
    curve: SpeedCurve(const <SpeedPoint>[
      SpeedPoint(0, 2),
      SpeedPoint(0.35, 2),
      SpeedPoint(0.5, 0.25),
      SpeedPoint(0.65, 2),
      SpeedPoint(1, 2),
    ]),
    description: 'Fast, slow hero moment in the middle, fast out.',
  ),
  SpeedCurvePreset(
    id: 'pulse',
    name: 'Pulse',
    curve: SpeedCurve(const <SpeedPoint>[
      SpeedPoint(0, 1),
      SpeedPoint(0.25, 2.5),
      SpeedPoint(0.5, 0.5),
      SpeedPoint(0.75, 2.5),
      SpeedPoint(1, 1),
    ]),
    description: 'Alternating fast/slow beats across the clip.',
  ),
];

/// Looks up a speed preset by [id]; throws [ArgumentError] if unknown.
SpeedCurvePreset speedCurvePresetById(String id) {
  for (final preset in speedCurvePresets) {
    if (preset.id == id) return preset;
  }
  throw ArgumentError.value(id, 'id', 'unknown speed curve preset');
}
