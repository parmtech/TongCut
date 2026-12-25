/// Cubic-bezier easing solver for keyframe graphs.
///
/// A CSS-style easing curve: fixed endpoints (0,0) and (1,1) with two
/// control points ([x1],[y1]) and ([x2],[y2]). Evaluating the easing at
/// progress `x` means solving the parametric curve `x(t) = x` for `t`
/// (Newton-Raphson with a bisection fallback, so it always converges for
/// valid curves) and returning `y(t)`.
library;

/// Immutable cubic-bezier easing curve.
///
/// [x1] and [x2] must lie in `[0, 1]` (this keeps `x(t)` monotonic, so
/// the easing is a function). [y1] and [y2] may overshoot `[0, 1]` for
/// anticipation/overshoot graphs, bounded to `[-2, 3]` to catch typos.
class CubicBezierEasing {
  const CubicBezierEasing(this.x1, this.y1, this.x2, this.y2)
    : assert(x1 >= 0 && x1 <= 1, 'x1 must be in [0, 1]'),
      assert(x2 >= 0 && x2 <= 1, 'x2 must be in [0, 1]');

  /// Validating constructor for values coming from files/UI (asserts are
  /// stripped in release builds, so untrusted input must go through here
  /// or [CubicBezierEasing.fromJson]).
  factory CubicBezierEasing.checked(
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    for (final entry in <String, double>{
      'x1': x1,
      'y1': y1,
      'x2': x2,
      'y2': y2,
    }.entries) {
      if (!entry.value.isFinite) {
        throw ArgumentError.value(
          entry.value,
          entry.key,
          'bezier control point must be finite',
        );
      }
    }
    if (x1 < 0 || x1 > 1) {
      throw ArgumentError.value(x1, 'x1', 'must be in [0, 1]');
    }
    if (x2 < 0 || x2 > 1) {
      throw ArgumentError.value(x2, 'x2', 'must be in [0, 1]');
    }
    if (y1 < -2 || y1 > 3) {
      throw ArgumentError.value(y1, 'y1', 'must be in [-2, 3]');
    }
    if (y2 < -2 || y2 > 3) {
      throw ArgumentError.value(y2, 'y2', 'must be in [-2, 3]');
    }
    return CubicBezierEasing(x1, y1, x2, y2);
  }

  factory CubicBezierEasing.fromJson(Map<String, Object?> json) {
    double read(String key) {
      final value = json[key];
      if (value is! num) {
        throw FormatException('bezier.$key must be a number, got $value');
      }
      return value.toDouble();
    }

    return CubicBezierEasing.checked(
      read('x1'),
      read('y1'),
      read('x2'),
      read('y2'),
    );
  }

  final double x1;
  final double y1;
  final double x2;
  final double y2;

  static const CubicBezierEasing linear = CubicBezierEasing(0, 0, 1, 1);
  static const CubicBezierEasing ease = CubicBezierEasing(0.25, 0.1, 0.25, 1);
  static const CubicBezierEasing easeIn = CubicBezierEasing(0.42, 0, 1, 1);
  static const CubicBezierEasing easeOut = CubicBezierEasing(0, 0, 0.58, 1);
  static const CubicBezierEasing easeInOut = CubicBezierEasing(
    0.42,
    0,
    0.58,
    1,
  );
  static const CubicBezierEasing easeInCubic = CubicBezierEasing(
    0.32,
    0,
    0.67,
    0,
  );
  static const CubicBezierEasing easeOutCubic = CubicBezierEasing(
    0.33,
    1,
    0.68,
    1,
  );
  static const CubicBezierEasing easeInOutCubic = CubicBezierEasing(
    0.65,
    0,
    0.35,
    1,
  );
  static const CubicBezierEasing easeOutBack = CubicBezierEasing(
    0.34,
    1.56,
    0.64,
    1,
  );
  static const CubicBezierEasing easeInBack = CubicBezierEasing(
    0.36,
    0,
    0.66,
    -0.56,
  );

  /// Named presets offered by the graph editor, in display order.
  static const Map<String, CubicBezierEasing> presets =
      <String, CubicBezierEasing>{
        'linear': linear,
        'ease': ease,
        'easeIn': easeIn,
        'easeOut': easeOut,
        'easeInOut': easeInOut,
        'easeInCubic': easeInCubic,
        'easeOutCubic': easeOutCubic,
        'easeInOutCubic': easeInOutCubic,
        'easeOutBack': easeOutBack,
        'easeInBack': easeInBack,
      };

  bool get isLinear => x1 == y1 && x2 == y2;

  double _sampleX(double t) {
    final u = 1 - t;
    return 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t;
  }

  double _sampleY(double t) {
    final u = 1 - t;
    return 3 * u * u * t * y1 + 3 * u * t * t * y2 + t * t * t;
  }

  double _sampleDerivativeX(double t) {
    final u = 1 - t;
    return 3 * u * u * x1 + 6 * u * t * (x2 - x1) + 3 * t * t * (1 - x2);
  }

  double _sampleDerivativeY(double t) {
    final u = 1 - t;
    return 3 * u * u * y1 + 6 * u * t * (y2 - y1) + 3 * t * t * (1 - y2);
  }

  /// Solves `x(t) = x` for `t`. Newton-Raphson first (fast path),
  /// bisection fallback whenever Newton stalls or leaves `[0, 1]`.
  double solveParameter(double x) {
    if (x <= 0) return 0;
    if (x >= 1) return 1;
    var t = x;
    for (var i = 0; i < 8; i++) {
      final error = _sampleX(t) - x;
      if (error.abs() < 1e-7) return t;
      final derivative = _sampleDerivativeX(t);
      if (derivative.abs() < 1e-6) break;
      t -= error / derivative;
      if (t < 0 || t > 1) break;
    }
    var low = 0.0;
    var high = 1.0;
    t = x;
    for (var i = 0; i < 40; i++) {
      final value = _sampleX(t);
      if ((value - x).abs() < 1e-7) return t;
      if (value < x) {
        low = t;
      } else {
        high = t;
      }
      t = (low + high) / 2;
    }
    return t;
  }

  /// Eased output for input progress [x] (clamped to `[0, 1]`).
  /// The result may lie outside `[0, 1]` for overshoot curves.
  double evaluate(double x) {
    if (!x.isFinite) {
      throw ArgumentError.value(x, 'x', 'progress must be finite');
    }
    if (x <= 0) return 0;
    if (x >= 1) return 1;
    if (isLinear) return x;
    return _sampleY(solveParameter(x));
  }

  /// `dy/dx` at progress [x] — the velocity multiplier a keyframe graph
  /// editor shows. Returns [double.infinity] (signed) at a vertical
  /// tangent instead of throwing.
  double derivative(double x) {
    if (!x.isFinite) {
      throw ArgumentError.value(x, 'x', 'progress must be finite');
    }
    final t = solveParameter(x.clamp(0.0, 1.0));
    final dx = _sampleDerivativeX(t);
    final dy = _sampleDerivativeY(t);
    if (dx.abs() < 1e-9) {
      if (dy.abs() >= 1e-9) {
        return dy > 0 ? double.infinity : double.negativeInfinity;
      }
      // 0/0 (e.g. linear/easeIn at t=1): L'Hôpital via second derivatives
      // B''(t) = 6(1-t)(P2-2P1) + 6t(1-2P2+P1) for endpoints 0 and 1.
      final ddx = 6 * (1 - t) * (x2 - 2 * x1) + 6 * t * (1 - 2 * x2 + x1);
      final ddy = 6 * (1 - t) * (y2 - 2 * y1) + 6 * t * (1 - 2 * y2 + y1);
      if (ddx.abs() < 1e-9) return 0;
      return ddy / ddx;
    }
    return dy / dx;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'x1': x1,
    'y1': y1,
    'x2': x2,
    'y2': y2,
  };

  @override
  bool operator ==(Object other) =>
      other is CubicBezierEasing &&
      other.x1 == x1 &&
      other.y1 == y1 &&
      other.x2 == x2 &&
      other.y2 == y2;

  @override
  int get hashCode => Object.hash(x1, y1, x2, y2);

  @override
  String toString() => 'CubicBezierEasing($x1, $y1, $x2, $y2)';
}
