/// Masks (linear / circle / rectangle / custom polygon / brush
/// cutout, feathered) -> FFmpeg `geq`
/// alpha expression, plus a pure-Dart reference alpha evaluation.
///
/// Coordinates are normalised 0..1 over the frame. Feather is a
/// smoothstep ramp of width [Mask.feather] (normalised units) centred
/// on the mask edge; the generated `geq` expression implements the same
/// smoothstep polynomial, sampled at pixel centres `(X+0.5)/W`.
/// Approximation notes, honestly:
/// * `geq` is a per-pixel CPU expression filter — correct but slow;
///   export should prefer a GPU/shader or pre-rendered alpha where
///   available. It is the portable fallback.
/// * Circle/rect rotation is exact in both the Dart reference and the
///   expression (cos/sin baked in as constants).
/// * Existing alpha is multiplied, not replaced.
/// On-device GPU mask parity is NOT RUN.
library;

import 'dart:math' as math;

import 'common.dart';

sealed class Mask {
  Mask({required double feather, required this.invert})
      : feather = checkRange(feather, 0, 1, 'feather');

  /// Feather width in normalised frame units, 0 = hard edge.
  final double feather;
  final bool invert;

  /// Signed distance to the mask edge in normalised units:
  /// negative inside, positive outside, 0 on the edge.
  double signedDistance(double x, double y);

  /// Reference alpha 0..1 at normalised point ([x], [y]).
  double evaluateAlpha(double x, double y) {
    final distance = signedDistance(x, y);
    double alpha;
    if (feather == 0) {
      alpha = distance <= 0 ? 1 : 0;
    } else {
      final t = clampDouble(0.5 - distance / feather, 0, 1);
      alpha = t * t * (3 - 2 * t);
    }
    return invert ? 1 - alpha : alpha;
  }

  /// FFmpeg expression for the signed distance, in terms of normalised
  /// `nx`/`ny` sub-expressions the caller substitutes. Implementations
  /// return an expression using the placeholder tokens `NX` and `NY`.
  String get _distanceExpression;

  /// Alpha expression override (brush cutout, whose keep/erase
  /// stroke order is not a signed-distance field). Null = derive
  /// alpha from [_distanceExpression] + feather. Uses NX/NY tokens.
  String? get _alphaExpression => null;

  /// Full `geq` filter multiplying alpha by this mask. Assumes an
  /// alpha-bearing format; [formatFilter] is prepended by default so
  /// the chain works on plain yuv420p input too.
  String toFfmpegGeqFilter({bool includeFormat = true}) {
    const nx = '((X+0.5)/W)';
    const ny = '((Y+0.5)/H)';
    final String alpha;
    if (_alphaExpression != null) {
      alpha = _alphaExpression!.replaceAll('NX', nx).replaceAll('NY', ny);
    } else if (feather == 0) {
      final distance =
          _distanceExpression.replaceAll('NX', nx).replaceAll('NY', ny);
      alpha = 'if(lte($distance,0),1,0)';
    } else {
      final distance =
          _distanceExpression.replaceAll('NX', nx).replaceAll('NY', ny);
      // st(0,t) stores the clamped ramp; ld(0) reuses it for smoothstep.
      alpha = 'st(0,clip(0.5-($distance)/${fmtNum(feather)},0,1))'
          '*0+ld(0)*ld(0)*(3-2*ld(0))';
    }
    final effective = invert ? '(1-($alpha))' : '($alpha)';
    final geq = "geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)'"
        ":a='alpha(X,Y)*$effective'";
    return includeFormat ? 'format=rgba,$geq' : geq;
  }

  Map<String, Object?> toJson();

  static Mask fromJson(Map<String, Object?> json) {
    final type = json['type'];
    final feather = jsonDouble(json, 'feather', 0, 1, fallback: 0);
    final invert = json['invert'];
    if (invert != null && invert is! bool) {
      throw const FormatException('mask invert must be a bool');
    }
    final inverted = invert as bool? ?? false;
    switch (type) {
      case 'linear':
        return LinearMask(
          angleDegrees:
              jsonDouble(json, 'angleDegrees', -360, 360, fallback: 0),
          position: jsonDouble(json, 'position', 0, 1, fallback: 0.5),
          feather: feather,
          invert: inverted,
        );
      case 'circle':
        return CircleMask(
          centreX: jsonDouble(json, 'centreX', 0, 1, fallback: 0.5),
          centreY: jsonDouble(json, 'centreY', 0, 1, fallback: 0.5),
          radiusX: jsonDouble(json, 'radiusX', 0.001, 1, fallback: 0.25),
          radiusY: jsonDouble(json, 'radiusY', 0.001, 1, fallback: 0.25),
          rotationDegrees:
              jsonDouble(json, 'rotationDegrees', -360, 360, fallback: 0),
          feather: feather,
          invert: inverted,
        );
      case 'rect':
        return RectMask(
          centreX: jsonDouble(json, 'centreX', 0, 1, fallback: 0.5),
          centreY: jsonDouble(json, 'centreY', 0, 1, fallback: 0.5),
          width: jsonDouble(json, 'width', 0.001, 1, fallback: 0.5),
          height: jsonDouble(json, 'height', 0.001, 1, fallback: 0.5),
          cornerRadius: jsonDouble(json, 'cornerRadius', 0, 0.5, fallback: 0),
          rotationDegrees:
              jsonDouble(json, 'rotationDegrees', -360, 360, fallback: 0),
          feather: feather,
          invert: inverted,
        );
      case 'polygon':
        return PolygonMask(
          points: _pointsFromJson(json['points']),
          feather: feather,
          invert: inverted,
        );
      case 'brush':
        final rawStrokes = json['strokes'];
        if (rawStrokes is! List || rawStrokes.isEmpty) {
          throw const FormatException('brush mask needs strokes');
        }
        return BrushMask(
          strokes: [
            for (final raw in rawStrokes)
              () {
                if (raw is! Map) {
                  throw const FormatException('brush stroke must be an object');
                }
                final stroke = raw.cast<String, Object?>();
                final erase = stroke['erase'];
                if (erase != null && erase is! bool) {
                  throw const FormatException('brush erase must be a bool');
                }
                return BrushStroke(
                  points: _pointsFromJson(stroke['points']),
                  radius:
                      jsonDouble(stroke, 'radius', 0.005, 0.5, fallback: 0.05),
                  erase: erase as bool? ?? false,
                );
              }(),
          ],
          feather: feather,
          invert: inverted,
        );
      default:
        throw FormatException('unknown mask type "$type"');
    }
  }
}

/// Half-plane mask: everything on one side of a line. [angleDegrees] is
/// the direction the mask fades toward (0 = left-to-right, mask covers
/// the left side); [position] is where the edge crosses the frame
/// centre axis, 0..1.
class LinearMask extends Mask {
  LinearMask({
    double angleDegrees = 0,
    double position = 0.5,
    super.feather = 0.1,
    super.invert = false,
  })  : angleDegrees = checkRange(angleDegrees, -360, 360, 'angleDegrees'),
        position = checkRange(position, 0, 1, 'position');

  final double angleDegrees;
  final double position;

  ({double dx, double dy}) get _direction {
    final radians = angleDegrees * math.pi / 180;
    return (dx: math.cos(radians), dy: math.sin(radians));
  }

  @override
  double signedDistance(double x, double y) {
    final direction = _direction;
    // Project the point relative to frame centre onto the fade
    // direction; the edge sits at (position - 0.5) along that axis.
    final projected = (x - 0.5) * direction.dx + (y - 0.5) * direction.dy;
    return projected - (position - 0.5);
  }

  @override
  String get _distanceExpression {
    final direction = _direction;
    return '((NX-0.5)*${fmtNum(direction.dx)}'
        '+(NY-0.5)*${fmtNum(direction.dy)}'
        '-${fmtNum(position - 0.5)})';
  }

  @override
  Map<String, Object?> toJson() => {
        'type': 'linear',
        'angleDegrees': angleDegrees,
        'position': position,
        'feather': feather,
        'invert': invert,
      };

  @override
  bool operator ==(Object other) =>
      other is LinearMask &&
      other.angleDegrees == angleDegrees &&
      other.position == position &&
      other.feather == feather &&
      other.invert == invert;

  @override
  int get hashCode => Object.hash(angleDegrees, position, feather, invert);
}

/// Elliptical mask (circle when radiusX == radiusY in square pixels;
/// radii are in normalised frame units, so aspect correction is the
/// caller's choice).
class CircleMask extends Mask {
  CircleMask({
    double centreX = 0.5,
    double centreY = 0.5,
    double radiusX = 0.25,
    double radiusY = 0.25,
    double rotationDegrees = 0,
    super.feather = 0.05,
    super.invert = false,
  })  : centreX = checkRange(centreX, 0, 1, 'centreX'),
        centreY = checkRange(centreY, 0, 1, 'centreY'),
        radiusX = checkRange(radiusX, 0.001, 1, 'radiusX'),
        radiusY = checkRange(radiusY, 0.001, 1, 'radiusY'),
        rotationDegrees =
            checkRange(rotationDegrees, -360, 360, 'rotationDegrees');

  final double centreX;
  final double centreY;
  final double radiusX;
  final double radiusY;
  final double rotationDegrees;

  ({double u, double v}) _local(double x, double y) {
    final radians = -rotationDegrees * math.pi / 180;
    final dx = x - centreX;
    final dy = y - centreY;
    return (
      u: dx * math.cos(radians) - dy * math.sin(radians),
      v: dx * math.sin(radians) + dy * math.cos(radians),
    );
  }

  @override
  double signedDistance(double x, double y) {
    final local = _local(x, y);
    final normalised = math.sqrt(
      (local.u / radiusX) * (local.u / radiusX) +
          (local.v / radiusY) * (local.v / radiusY),
    );
    // Approximate true distance by scaling with the smaller radius;
    // exact for circles, close for mild ellipses. The geq expression
    // uses the identical formula so reference and export agree.
    return (normalised - 1) * math.min(radiusX, radiusY);
  }

  @override
  String get _distanceExpression {
    final radians = -rotationDegrees * math.pi / 180;
    final cos = fmtNum(math.cos(radians));
    final sin = fmtNum(math.sin(radians));
    final u = '((NX-${fmtNum(centreX)})*$cos-(NY-${fmtNum(centreY)})*$sin)';
    final v = '((NX-${fmtNum(centreX)})*$sin+(NY-${fmtNum(centreY)})*$cos)';
    final scale = fmtNum(math.min(radiusX, radiusY));
    return '((sqrt(pow($u/${fmtNum(radiusX)},2)'
        '+pow($v/${fmtNum(radiusY)},2))-1)*$scale)';
  }

  @override
  Map<String, Object?> toJson() => {
        'type': 'circle',
        'centreX': centreX,
        'centreY': centreY,
        'radiusX': radiusX,
        'radiusY': radiusY,
        'rotationDegrees': rotationDegrees,
        'feather': feather,
        'invert': invert,
      };

  @override
  bool operator ==(Object other) =>
      other is CircleMask &&
      other.centreX == centreX &&
      other.centreY == centreY &&
      other.radiusX == radiusX &&
      other.radiusY == radiusY &&
      other.rotationDegrees == rotationDegrees &&
      other.feather == feather &&
      other.invert == invert;

  @override
  int get hashCode => Object.hash(
        centreX,
        centreY,
        radiusX,
        radiusY,
        rotationDegrees,
        feather,
        invert,
      );
}

/// Rounded-rectangle mask via the standard box SDF.
class RectMask extends Mask {
  RectMask({
    double centreX = 0.5,
    double centreY = 0.5,
    double width = 0.5,
    double height = 0.5,
    double cornerRadius = 0,
    double rotationDegrees = 0,
    super.feather = 0.05,
    super.invert = false,
  })  : centreX = checkRange(centreX, 0, 1, 'centreX'),
        centreY = checkRange(centreY, 0, 1, 'centreY'),
        width = checkRange(width, 0.001, 1, 'width'),
        height = checkRange(height, 0.001, 1, 'height'),
        cornerRadius = checkRange(cornerRadius, 0, 0.5, 'cornerRadius'),
        rotationDegrees =
            checkRange(rotationDegrees, -360, 360, 'rotationDegrees') {
    if (cornerRadius > math.min(width, height) / 2) {
      throw ArgumentError(
        'cornerRadius $cornerRadius exceeds half the smaller side '
        '(${math.min(width, height) / 2})',
      );
    }
  }

  final double centreX;
  final double centreY;
  final double width;
  final double height;
  final double cornerRadius;
  final double rotationDegrees;

  ({double u, double v}) _local(double x, double y) {
    final radians = -rotationDegrees * math.pi / 180;
    final dx = x - centreX;
    final dy = y - centreY;
    return (
      u: dx * math.cos(radians) - dy * math.sin(radians),
      v: dx * math.sin(radians) + dy * math.cos(radians),
    );
  }

  @override
  double signedDistance(double x, double y) {
    final local = _local(x, y);
    final qx = local.u.abs() - (width / 2 - cornerRadius);
    final qy = local.v.abs() - (height / 2 - cornerRadius);
    final outside =
        math.sqrt(math.pow(math.max(qx, 0), 2) + math.pow(math.max(qy, 0), 2));
    final inside = math.min(math.max(qx, qy), 0);
    return outside + inside - cornerRadius;
  }

  @override
  String get _distanceExpression {
    final radians = -rotationDegrees * math.pi / 180;
    final cos = fmtNum(math.cos(radians));
    final sin = fmtNum(math.sin(radians));
    final u = '((NX-${fmtNum(centreX)})*$cos-(NY-${fmtNum(centreY)})*$sin)';
    final v = '((NX-${fmtNum(centreX)})*$sin+(NY-${fmtNum(centreY)})*$cos)';
    final qx = '(abs($u)-${fmtNum(width / 2 - cornerRadius)})';
    final qy = '(abs($v)-${fmtNum(height / 2 - cornerRadius)})';
    return '(sqrt(pow(max($qx,0),2)+pow(max($qy,0),2))'
        '+min(max($qx,$qy),0)-${fmtNum(cornerRadius)})';
  }

  @override
  Map<String, Object?> toJson() => {
        'type': 'rect',
        'centreX': centreX,
        'centreY': centreY,
        'width': width,
        'height': height,
        'cornerRadius': cornerRadius,
        'rotationDegrees': rotationDegrees,
        'feather': feather,
        'invert': invert,
      };

  @override
  bool operator ==(Object other) =>
      other is RectMask &&
      other.centreX == centreX &&
      other.centreY == centreY &&
      other.width == width &&
      other.height == height &&
      other.cornerRadius == cornerRadius &&
      other.rotationDegrees == rotationDegrees &&
      other.feather == feather &&
      other.invert == invert;

  @override
  int get hashCode => Object.hash(
        centreX,
        centreY,
        width,
        height,
        cornerRadius,
        rotationDegrees,
        feather,
        invert,
      );
}

/// One normalised mask point (0..1 frame coordinates).
typedef MaskPoint = ({double x, double y});

List<MaskPoint> _pointsFromJson(Object? raw) {
  if (raw is! List) {
    throw const FormatException('mask points must be a list');
  }
  return [
    for (final entry in raw)
      () {
        if (entry is! Map) {
          throw const FormatException('mask point must be an object');
        }
        final point = entry.cast<String, Object?>();
        try {
          return (
            x: jsonDouble(point, 'x', 0, 1),
            y: jsonDouble(point, 'y', 0, 1),
          );
        } on ArgumentError catch (e) {
          throw FormatException('mask point out of range: ${e.message}');
        }
      }(),
  ];
}

List<MaskPoint> _checkedPoints(
  List<MaskPoint> points, {
  required int min,
  required int max,
  required String what,
}) {
  if (points.length < min || points.length > max) {
    throw ArgumentError('$what needs $min..$max points, got ${points.length}');
  }
  for (final point in points) {
    checkRange(point.x, 0, 1, '$what point x');
    checkRange(point.y, 0, 1, '$what point y');
  }
  return List.unmodifiable(points);
}

double _segmentDistance(
  double x,
  double y,
  MaskPoint a,
  MaskPoint b,
) {
  final dx = b.x - a.x;
  final dy = b.y - a.y;
  final lengthSq = dx * dx + dy * dy;
  final t = lengthSq == 0
      ? 0.0
      : clampDouble(((x - a.x) * dx + (y - a.y) * dy) / lengthSq, 0, 1);
  final px = a.x + dx * t - x;
  final py = a.y + dy * t - y;
  return math.sqrt(px * px + py * py);
}

/// FFmpeg expression for distance from (NX,NY) to segment a-b.
String _segmentDistanceExpression(MaskPoint a, MaskPoint b) {
  final dx = b.x - a.x;
  final dy = b.y - a.y;
  final lengthSq = dx * dx + dy * dy;
  if (lengthSq == 0) {
    return 'sqrt(pow(NX-${fmtNum(a.x)},2)+pow(NY-${fmtNum(a.y)},2))';
  }
  final t = 'clip(((NX-${fmtNum(a.x)})*${fmtNum(dx)}'
      '+(NY-${fmtNum(a.y)})*${fmtNum(dy)})/${fmtNum(lengthSq)},0,1)';
  // st/ld slots are per-expression; nested segment expressions in
  // one alpha expression would clobber each other, so inline t.
  return 'sqrt(pow(${fmtNum(a.x)}+${fmtNum(dx)}*($t)-NX,2)'
      '+pow(${fmtNum(a.y)}+${fmtNum(dy)}*($t)-NY,2))';
}

String _minExpression(List<String> parts) {
  var expr = parts.first;
  for (final part in parts.skip(1)) {
    expr = 'min($expr,$part)';
  }
  return expr;
}

/// Custom-shape mask: a closed polygon the user taps out point by
/// point. Inside test is even-odd ray casting; signed distance is
/// the exact distance to the nearest edge, signed by inside/outside,
/// in both the Dart reference and the geq expression (crossing
/// parity via mod(sum,2)), so feather matches preview=export.
class PolygonMask extends Mask {
  PolygonMask({
    required List<MaskPoint> points,
    super.feather = 0.02,
    super.invert = false,
  }) : points = _checkedPoints(points, min: 3, max: 64, what: 'polygon mask');

  final List<MaskPoint> points;

  bool _inside(double x, double y) {
    var inside = false;
    for (var i = 0, j = points.length - 1; i < points.length; j = i++) {
      final a = points[i];
      final b = points[j];
      if ((a.y > y) != (b.y > y) &&
          x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x) {
        inside = !inside;
      }
    }
    return inside;
  }

  @override
  double signedDistance(double x, double y) {
    var distance = double.infinity;
    for (var i = 0; i < points.length; i++) {
      distance = math.min(
        distance,
        _segmentDistance(x, y, points[i], points[(i + 1) % points.length]),
      );
    }
    return _inside(x, y) ? -distance : distance;
  }

  @override
  String get _distanceExpression {
    final distances = <String>[];
    final crossings = <String>[];
    for (var i = 0; i < points.length; i++) {
      final a = points[i];
      final b = points[(i + 1) % points.length];
      distances.add(_segmentDistanceExpression(a, b));
      if (a.y != b.y) {
        // ((a.y>NY) != (b.y>NY)) and NX left of the edge crossing.
        final straddle = 'abs(gt(${fmtNum(a.y)},NY)-gt(${fmtNum(b.y)},NY))';
        final crossingX = '(${fmtNum(b.x - a.x)}*(NY-${fmtNum(a.y)})'
            '/${fmtNum(b.y - a.y)}+${fmtNum(a.x)})';
        crossings.add('($straddle*lt(NX,$crossingX))');
      }
    }
    final parity = crossings.isEmpty ? '0' : 'mod(${crossings.join('+')},2)';
    return '(${_minExpression(distances)}*(1-2*($parity)))';
  }

  @override
  Map<String, Object?> toJson() => {
        'type': 'polygon',
        'points': [
          for (final point in points) {'x': point.x, 'y': point.y},
        ],
        'feather': feather,
        'invert': invert,
      };

  @override
  bool operator ==(Object other) =>
      other is PolygonMask &&
      other.feather == feather &&
      other.invert == invert &&
      other.points.length == points.length &&
      [
        for (var i = 0; i < points.length; i++) other.points[i] == points[i],
      ].every((equal) => equal);

  @override
  int get hashCode => Object.hash(feather, invert, Object.hashAll(points));
}

/// One brush stroke of a [BrushMask]: a polyline of normalised
/// points swept with [radius] (normalised units). Keep strokes add
/// to the cutout, erase strokes remove from it, in stroke order.
class BrushStroke {
  BrushStroke({
    required List<MaskPoint> points,
    double radius = 0.05,
    this.erase = false,
  })  : points = _checkedPoints(points, min: 1, max: 128, what: 'brush stroke'),
        radius = checkRange(radius, 0.005, 0.5, 'brush radius');

  final List<MaskPoint> points;
  final double radius;
  final bool erase;

  /// Distance to the stroke centreline minus radius (negative =
  /// covered by the brush).
  double signedDistance(double x, double y) {
    var distance = double.infinity;
    if (points.length == 1) {
      final dx = x - points.single.x;
      final dy = y - points.single.y;
      distance = math.sqrt(dx * dx + dy * dy);
    } else {
      for (var i = 0; i + 1 < points.length; i++) {
        distance = math.min(
            distance, _segmentDistance(x, y, points[i], points[i + 1]));
      }
    }
    return distance - radius;
  }

  String get _distanceExpression {
    final String centreline;
    if (points.length == 1) {
      centreline = _segmentDistanceExpression(points.single, points.single);
    } else {
      centreline = _minExpression([
        for (var i = 0; i + 1 < points.length; i++)
          _segmentDistanceExpression(points[i], points[i + 1]),
      ]);
    }
    return '(($centreline)-${fmtNum(radius)})';
  }

  Map<String, Object?> toJson() => {
        'points': [
          for (final point in points) {'x': point.x, 'y': point.y},
        ],
        'radius': radius,
        'erase': erase,
      };

  @override
  bool operator ==(Object other) =>
      other is BrushStroke &&
      other.radius == radius &&
      other.erase == erase &&
      other.points.length == points.length &&
      [
        for (var i = 0; i < points.length; i++) other.points[i] == points[i],
      ].every((equal) => equal);

  @override
  int get hashCode => Object.hash(radius, erase, Object.hashAll(points));
}

/// Manual brush cutout (classic, no AI): the user paints keep
/// strokes to cut a subject out (everything unpainted is removed)
/// and/or erase strokes to punch holes (starting from the whole
/// frame when there are no keep strokes). Strokes apply in order
/// with the same smoothstep feather in the Dart reference and the
/// geq expression, so preview=export.
class BrushMask extends Mask {
  BrushMask({
    required List<BrushStroke> strokes,
    super.feather = 0.02,
    super.invert = false,
  }) : strokes = _checkedStrokes(strokes);

  static List<BrushStroke> _checkedStrokes(List<BrushStroke> strokes) {
    if (strokes.isEmpty || strokes.length > 32) {
      throw ArgumentError(
        'brush mask needs 1..32 strokes, got ${strokes.length}',
      );
    }
    return List.unmodifiable(strokes);
  }

  final List<BrushStroke> strokes;

  bool get _hasKeep => strokes.any((stroke) => !stroke.erase);

  double _cover(double signedDistance) {
    if (feather == 0) return signedDistance <= 0 ? 1 : 0;
    final t = clampDouble(0.5 - signedDistance / feather, 0, 1);
    return t * t * (3 - 2 * t);
  }

  @override
  double evaluateAlpha(double x, double y) {
    var alpha = _hasKeep ? 0.0 : 1.0;
    for (final stroke in strokes) {
      final cover = _cover(stroke.signedDistance(x, y));
      alpha = stroke.erase ? alpha * (1 - cover) : math.max(alpha, cover);
    }
    return invert ? 1 - alpha : alpha;
  }

  /// Approximate signed distance for callers that need one: distance
  /// to the nearest stroke edge, signed by whether the resulting
  /// alpha keeps the point. Alpha itself is [evaluateAlpha] (stroke
  /// order is not a true SDF, and this does not pretend otherwise).
  @override
  double signedDistance(double x, double y) {
    var distance = double.infinity;
    for (final stroke in strokes) {
      distance = math.min(distance, stroke.signedDistance(x, y).abs());
    }
    return evaluateAlpha(x, y) >= 0.5 ? -distance : distance;
  }

  @override
  String get _distanceExpression =>
      throw StateError('brush mask alpha is not a signed-distance field');

  @override
  String get _alphaExpression {
    var alpha = _hasKeep ? '0' : '1';
    for (final stroke in strokes) {
      final distance = stroke._distanceExpression;
      final String cover;
      if (feather == 0) {
        cover = 'if(lte($distance,0),1,0)';
      } else {
        // Smoothstep of the clamped ramp, inlined (no st/ld: nested
        // stroke expressions would clobber shared slots).
        final t = 'clip(0.5-($distance)/${fmtNum(feather)},0,1)';
        cover = '(($t)*($t)*(3-2*($t)))';
      }
      alpha = stroke.erase ? '(($alpha)*(1-($cover)))' : 'max($alpha,$cover)';
    }
    return alpha;
  }

  @override
  Map<String, Object?> toJson() => {
        'type': 'brush',
        'strokes': [for (final stroke in strokes) stroke.toJson()],
        'feather': feather,
        'invert': invert,
      };

  @override
  bool operator ==(Object other) =>
      other is BrushMask &&
      other.feather == feather &&
      other.invert == invert &&
      other.strokes.length == strokes.length &&
      [
        for (var i = 0; i < strokes.length; i++) other.strokes[i] == strokes[i],
      ].every((equal) => equal);

  @override
  int get hashCode => Object.hash(feather, invert, Object.hashAll(strokes));
}
