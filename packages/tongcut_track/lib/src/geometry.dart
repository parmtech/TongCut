/// Small 2D geometry primitives shared by stabilization and tracking.
///
/// Coordinate conventions used across this package:
/// * Tracking positions are *normalized*: (0,0) is the frame's top-left,
///   (1,1) its bottom-right. x and y are normalized independently, so a
///   normalized delta is not isotropic unless the frame is square.
/// * Stabilization corrections are in *pixels* of the source frame,
///   because crop/zoom compensation is a pixel-margin calculation.
/// * Rotations are radians, positive = clockwise in screen space
///   (y axis pointing down), matching FFmpeg `rotate` sign for small
///   angles as applied to image content.
library;

import 'dart:math' as math;

/// Immutable 2D vector / point.
class Vec2 {
  const Vec2(this.x, this.y);

  static const Vec2 zero = Vec2(0, 0);
  static const Vec2 center = Vec2(0.5, 0.5);

  final double x;
  final double y;

  Vec2 operator +(Vec2 other) => Vec2(x + other.x, y + other.y);
  Vec2 operator -(Vec2 other) => Vec2(x - other.x, y - other.y);
  Vec2 operator *(double scalar) => Vec2(x * scalar, y * scalar);
  Vec2 operator /(double scalar) => Vec2(x / scalar, y / scalar);
  Vec2 operator -() => Vec2(-x, -y);

  double get length => math.sqrt(x * x + y * y);
  double get angleRad => math.atan2(y, x);

  /// Rotates this vector by [radians] (screen-space, y down).
  Vec2 rotated(double radians) {
    final c = math.cos(radians);
    final s = math.sin(radians);
    return Vec2(x * c - y * s, x * s + y * c);
  }

  Vec2 lerpTo(Vec2 other, double t) =>
      Vec2(x + (other.x - x) * t, y + (other.y - y) * t);

  /// Converts a normalized position to pixels for a [width]x[height]
  /// frame.
  Vec2 toPixels(double width, double height) => Vec2(x * width, y * height);

  Map<String, Object?> toJson() => {'x': x, 'y': y};

  static Vec2 fromJson(Map<String, Object?> json) => Vec2(
        (json['x']! as num).toDouble(),
        (json['y']! as num).toDouble(),
      );

  @override
  bool operator ==(Object other) =>
      other is Vec2 && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);

  @override
  String toString() => 'Vec2($x, $y)';
}

/// A similarity transform: uniform scale + rotation + translation.
/// `apply(p) = R(rotation) * scale * p + translation`.
///
/// This is the transform family used both for stabilization correction
/// (per frame) and for attaching a layer to a motion track. Full affine
/// / homography is deliberately out of scope for S14: similarity is what
/// a 2-point track determines exactly and what crop/zoom compensation
/// can hide without warping the image.
class SimilarityTransform {
  const SimilarityTransform({
    this.translation = Vec2.zero,
    this.scale = 1,
    this.rotationRad = 0,
  });

  static const SimilarityTransform identity = SimilarityTransform();

  final Vec2 translation;
  final double scale;
  final double rotationRad;

  Vec2 apply(Vec2 point) => point.rotated(rotationRad) * scale + translation;

  /// Composition: `this ∘ other` (apply [other] first, then this).
  SimilarityTransform compose(SimilarityTransform other) {
    return SimilarityTransform(
      translation: apply(other.translation),
      scale: scale * other.scale,
      rotationRad: rotationRad + other.rotationRad,
    );
  }

  SimilarityTransform inverse() {
    if (scale == 0) {
      throw StateError('cannot invert a zero-scale transform');
    }
    final invScale = 1 / scale;
    return SimilarityTransform(
      translation: (-translation).rotated(-rotationRad) * invScale,
      scale: invScale,
      rotationRad: -rotationRad,
    );
  }

  /// Interpolates toward [other]; rotation takes the shortest arc and
  /// scale interpolates geometrically (so 1→4 passes through 2).
  SimilarityTransform lerpTo(SimilarityTransform other, double t) {
    return SimilarityTransform(
      translation: translation.lerpTo(other.translation, t),
      scale: math.exp(
        math.log(scale) + (math.log(other.scale) - math.log(scale)) * t,
      ),
      rotationRad:
          rotationRad + shortestAngleDelta(rotationRad, other.rotationRad) * t,
    );
  }

  /// The similarity transform that maps segment [fromA]→[fromB] onto
  /// [toA]→[toB]. This is how a 2-point track yields scale + rotation.
  static SimilarityTransform fromSegmentPair({
    required Vec2 fromA,
    required Vec2 fromB,
    required Vec2 toA,
    required Vec2 toB,
  }) {
    final fromDelta = fromB - fromA;
    final toDelta = toB - toA;
    if (fromDelta.length == 0) {
      throw ArgumentError('reference segment has zero length');
    }
    final scale = toDelta.length / fromDelta.length;
    final rotation = toDelta.angleRad - fromDelta.angleRad;
    final mapped = fromA.rotated(rotation) * scale;
    return SimilarityTransform(
      translation: toA - mapped,
      scale: scale,
      rotationRad: rotation,
    );
  }

  Map<String, Object?> toJson() => {
        'translation': translation.toJson(),
        'scale': scale,
        'rotationRad': rotationRad,
      };

  static SimilarityTransform fromJson(Map<String, Object?> json) =>
      SimilarityTransform(
        translation: Vec2.fromJson(
            (json['translation']! as Map).cast<String, Object?>()),
        scale: (json['scale']! as num).toDouble(),
        rotationRad: (json['rotationRad']! as num).toDouble(),
      );

  @override
  String toString() => 'SimilarityTransform(t: $translation, scale: $scale, '
      'rotationRad: $rotationRad)';
}

/// Signed smallest rotation from [from] to [to], in (-π, π].
double shortestAngleDelta(double from, double to) {
  var delta = (to - from) % (2 * math.pi);
  if (delta > math.pi) delta -= 2 * math.pi;
  if (delta <= -math.pi) delta += 2 * math.pi;
  return delta;
}

/// Clamps [value] into [low, high]. (Local helper; avoids depending on
/// num.clamp's num return type under strict casts.)
double clampDouble(double value, double low, double high) =>
    value < low ? low : (value > high ? high : value);
