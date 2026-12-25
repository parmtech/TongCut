/// Helpers for building FFmpeg filter strings.
///
/// FFmpeg filter-graph syntax reminder (verified against the local
/// FFmpeg 9.1 build in tool/ffmpeg_smoke.dart): option values that
/// contain `,` `:` `;` `[` `]` must be single-quoted, e.g.
/// `crop=320:240:x='if(lt(t,1),10,20)':y=0`. The builders in this
/// package always quote expressions.
library;

/// Formats a double for an FFmpeg expression: no trailing zeros, no
/// scientific notation for the magnitudes we emit, `-0` normalized.
String fmtNum(double value) {
  if (value == 0) return '0';
  var text = value.toStringAsFixed(6);
  if (text.contains('.')) {
    text = text.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
  return text == '-0' ? '0' : text;
}

/// One (timeSeconds, value) knot of a piecewise-linear function of `t`.
class TimeValue {
  const TimeValue(this.timeSeconds, this.value);
  final double timeSeconds;
  final double value;
}

/// Builds an FFmpeg expression evaluating the piecewise-linear
/// interpolation of [points] at frame time `t`.
///
/// * Before the first knot / after the last, the end value is held.
/// * A single knot yields a constant expression.
/// * [points] must be sorted by time with strictly increasing times.
///
/// The expression is a nested `if(lt(t,...),lerp,...)` chain, so its
/// size grows linearly with knots — callers should decimate first
/// (see [decimateTimeValues]). Crop/rotate evaluate their expressions
/// per frame, which is what makes time-varying correction possible in
/// a single filter chain.
String piecewiseLinearExpr(List<TimeValue> points) {
  if (points.isEmpty) {
    throw ArgumentError('piecewiseLinearExpr needs at least one point');
  }
  for (var i = 1; i < points.length; i++) {
    if (points[i].timeSeconds <= points[i - 1].timeSeconds) {
      throw ArgumentError('points must have strictly increasing times');
    }
  }
  if (points.length == 1) return fmtNum(points.single.value);

  // Build from the tail: after the last knot, hold its value.
  var expr = fmtNum(points.last.value);
  for (var i = points.length - 2; i >= 0; i--) {
    final a = points[i];
    final b = points[i + 1];
    final dt = b.timeSeconds - a.timeSeconds;
    final slope = (b.value - a.value) / dt;
    final segment = slope == 0
        ? fmtNum(a.value)
        : '(${fmtNum(a.value)}+${fmtNum(slope)}*(t-${fmtNum(a.timeSeconds)}))';
    expr = 'if(lt(t,${fmtNum(b.timeSeconds)}),$segment,$expr)';
  }
  return expr;
}

/// Reduces [points] to at most [maxPoints] knots by even stride,
/// always keeping the first and last. This is a size guard for filter
/// expressions, not a quality feature: stride decimation can drop a
/// sharp correction peak, so [maxPoints] should stay generous
/// (default callers use 240, i.e. ~4 knots/second for a minute clip).
List<TimeValue> decimateTimeValues(List<TimeValue> points, int maxPoints) {
  if (maxPoints < 2) {
    throw ArgumentError.value(maxPoints, 'maxPoints', 'must be >= 2');
  }
  if (points.length <= maxPoints) return List.of(points);
  final result = <TimeValue>[];
  final step = (points.length - 1) / (maxPoints - 1);
  for (var i = 0; i < maxPoints; i++) {
    result.add(points[(i * step).round()]);
  }
  // Rounding can duplicate an index when step < 1 (not possible here
  // since length > maxPoints), but keep times strictly increasing for
  // piecewiseLinearExpr regardless.
  final deduped = <TimeValue>[result.first];
  for (final point in result.skip(1)) {
    if (point.timeSeconds > deduped.last.timeSeconds) deduped.add(point);
  }
  return deduped;
}

/// Single-quotes an expression for embedding in a filter string.
/// Expressions built here never contain a single quote themselves.
String quoteExpr(String expr) => "'$expr'";
