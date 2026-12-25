/// 2D layer transform state produced by keyframes and animation presets.
library;

/// Immutable transform/opacity state of one layer at one instant.
///
/// [offsetX]/[offsetY] are normalised to the frame size (`1.0` = one full
/// frame width/height, positive right/down), so the same preset works at
/// every canvas ratio. [scale] is a multiplier (`1.0` = natural size),
/// [rotationDegrees] is clockwise, [opacity] is `[0, 1]`, and
/// [blurSigma] is a Gaussian blur radius in pixels at 1080p reference
/// (the renderer scales it; `0` = sharp).
class TransformState {
  const TransformState({
    this.offsetX = 0,
    this.offsetY = 0,
    this.scale = 1,
    this.rotationDegrees = 0,
    this.opacity = 1,
    this.blurSigma = 0,
  });

  factory TransformState.checked({
    double offsetX = 0,
    double offsetY = 0,
    double scale = 1,
    double rotationDegrees = 0,
    double opacity = 1,
    double blurSigma = 0,
  }) {
    final values = <String, double>{
      'offsetX': offsetX,
      'offsetY': offsetY,
      'scale': scale,
      'rotationDegrees': rotationDegrees,
      'opacity': opacity,
      'blurSigma': blurSigma,
    };
    for (final entry in values.entries) {
      if (!entry.value.isFinite) {
        throw ArgumentError.value(
          entry.value,
          entry.key,
          'transform value must be finite',
        );
      }
    }
    if (scale <= 0) {
      throw ArgumentError.value(scale, 'scale', 'must be > 0');
    }
    if (opacity < 0 || opacity > 1) {
      throw ArgumentError.value(opacity, 'opacity', 'must be in [0, 1]');
    }
    if (blurSigma < 0) {
      throw ArgumentError.value(blurSigma, 'blurSigma', 'must be >= 0');
    }
    return TransformState(
      offsetX: offsetX,
      offsetY: offsetY,
      scale: scale,
      rotationDegrees: rotationDegrees,
      opacity: opacity,
      blurSigma: blurSigma,
    );
  }

  factory TransformState.fromJson(Map<String, Object?> json) {
    double read(String key, double fallback) {
      final value = json[key];
      if (value == null) return fallback;
      if (value is! num) {
        throw FormatException('transform.$key must be a number, got $value');
      }
      return value.toDouble();
    }

    return TransformState.checked(
      offsetX: read('offsetX', 0),
      offsetY: read('offsetY', 0),
      scale: read('scale', 1),
      rotationDegrees: read('rotationDegrees', 0),
      opacity: read('opacity', 1),
      blurSigma: read('blurSigma', 0),
    );
  }

  static const TransformState identity = TransformState();

  final double offsetX;
  final double offsetY;
  final double scale;
  final double rotationDegrees;
  final double opacity;
  final double blurSigma;

  bool get isIdentity =>
      offsetX == 0 &&
      offsetY == 0 &&
      scale == 1 &&
      rotationDegrees == 0 &&
      opacity == 1 &&
      blurSigma == 0;

  /// Linear interpolation towards [other] by [t]. [t] may overshoot
  /// `[0, 1]` (bezier overshoot); opacity is clamped back to `[0, 1]`
  /// and scale floored above zero so the result stays renderable.
  TransformState lerp(TransformState other, double t) {
    double mix(double a, double b) => a + (b - a) * t;
    final mixedScale = mix(scale, other.scale);
    return TransformState(
      offsetX: mix(offsetX, other.offsetX),
      offsetY: mix(offsetY, other.offsetY),
      scale: mixedScale < 0.001 ? 0.001 : mixedScale,
      rotationDegrees: mix(rotationDegrees, other.rotationDegrees),
      opacity: mix(opacity, other.opacity).clamp(0.0, 1.0),
      blurSigma: mix(blurSigma, other.blurSigma).clamp(0.0, double.infinity),
    );
  }

  /// Composes two simultaneous animations (e.g. an in-animation and an
  /// out-animation overlapping): offsets and rotation add, scale and
  /// opacity multiply, blur takes the stronger of the two.
  TransformState compose(TransformState other) => TransformState(
    offsetX: offsetX + other.offsetX,
    offsetY: offsetY + other.offsetY,
    scale: scale * other.scale,
    rotationDegrees: rotationDegrees + other.rotationDegrees,
    opacity: (opacity * other.opacity).clamp(0.0, 1.0),
    blurSigma: blurSigma > other.blurSigma ? blurSigma : other.blurSigma,
  );

  TransformState copyWith({
    double? offsetX,
    double? offsetY,
    double? scale,
    double? rotationDegrees,
    double? opacity,
    double? blurSigma,
  }) => TransformState.checked(
    offsetX: offsetX ?? this.offsetX,
    offsetY: offsetY ?? this.offsetY,
    scale: scale ?? this.scale,
    rotationDegrees: rotationDegrees ?? this.rotationDegrees,
    opacity: opacity ?? this.opacity,
    blurSigma: blurSigma ?? this.blurSigma,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'offsetX': offsetX,
    'offsetY': offsetY,
    'scale': scale,
    'rotationDegrees': rotationDegrees,
    'opacity': opacity,
    'blurSigma': blurSigma,
  };

  @override
  bool operator ==(Object other) =>
      other is TransformState &&
      other.offsetX == offsetX &&
      other.offsetY == offsetY &&
      other.scale == scale &&
      other.rotationDegrees == rotationDegrees &&
      other.opacity == opacity &&
      other.blurSigma == blurSigma;

  @override
  int get hashCode =>
      Object.hash(offsetX, offsetY, scale, rotationDegrees, opacity, blurSigma);

  @override
  String toString() =>
      'TransformState(offsetX: $offsetX, offsetY: $offsetY, '
      'scale: $scale, rotationDegrees: $rotationDegrees, '
      'opacity: $opacity, blurSigma: $blurSigma)';
}
