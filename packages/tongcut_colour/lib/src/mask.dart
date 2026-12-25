/// S13 masks (linear / circle / rectangle, feathered) -> FFmpeg `geq`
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

  /// Full `geq` filter multiplying alpha by this mask. Assumes an
  /// alpha-bearing format; [formatFilter] is prepended by default so
  /// the chain works on plain yuv420p input too.
  String toFfmpegGeqFilter({bool includeFormat = true}) {
    const nx = '((X+0.5)/W)';
    const ny = '((Y+0.5)/H)';
    final distance =
        _distanceExpression.replaceAll('NX', nx).replaceAll('NY', ny);
    final String alpha;
    if (feather == 0) {
      alpha = 'if(lte($distance,0),1,0)';
    } else {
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
