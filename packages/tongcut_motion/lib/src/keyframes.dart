/// Keyframe tracks and graph-evaluation helpers.
///
/// Times are clip-local seconds (double). A track evaluates one numeric
/// property (position, scale, rotation, opacity, volume, effect amount…)
/// at any time; [TransformKeyframeTracks] bundles the standard layer
/// properties into a [TransformState].
library;

import 'bezier.dart';
import 'transform.dart';

/// How a segment between two keyframes interpolates.
enum KeyframeInterpolation {
  /// Jump: hold the left value until the next keyframe.
  hold,

  /// Straight line.
  linear,

  /// Cubic-bezier easing stored on the left keyframe.
  bezier,

  /// Quadratic ease-in (`x^2`) — N4b: the polynomial easings match
  /// tongcut_core's `Easing` and compile to exact FFmpeg expressions,
  /// so preview evaluation and export agree bit-for-bit on the curve.
  easeIn,

  /// Quadratic ease-out (`1 - (1 - x)^2`).
  easeOut,

  /// Quadratic ease-in-out (tongcut_core `Easing.easeInOut`).
  easeInOut,
}

/// One keyframe: [value] at [timeSeconds], plus how the segment *to the
/// next* keyframe interpolates ([interpolation] + [easing]).
class Keyframe {
  const Keyframe(
    this.timeSeconds,
    this.value, {
    this.interpolation = KeyframeInterpolation.bezier,
    this.easing = CubicBezierEasing.easeInOut,
  });

  factory Keyframe.checked(
    double timeSeconds,
    double value, {
    KeyframeInterpolation interpolation = KeyframeInterpolation.bezier,
    CubicBezierEasing easing = CubicBezierEasing.easeInOut,
  }) {
    if (!timeSeconds.isFinite || timeSeconds < 0) {
      throw ArgumentError.value(
        timeSeconds,
        'timeSeconds',
        'must be finite and >= 0',
      );
    }
    if (!value.isFinite) {
      throw ArgumentError.value(value, 'value', 'must be finite');
    }
    CubicBezierEasing.checked(easing.x1, easing.y1, easing.x2, easing.y2);
    return Keyframe(
      timeSeconds,
      value,
      interpolation: interpolation,
      easing: easing,
    );
  }

  factory Keyframe.fromJson(Map<String, Object?> json) {
    final time = json['time'];
    final value = json['value'];
    if (time is! num || value is! num) {
      throw FormatException('keyframe needs numeric time and value: $json');
    }
    final rawInterpolation = json['interpolation'];
    final interpolation = KeyframeInterpolation.values.firstWhere(
      (candidate) => candidate.name == rawInterpolation,
      orElse: () => throw FormatException(
        'unknown keyframe interpolation: $rawInterpolation',
      ),
    );
    final rawEasing = json['easing'];
    final easing = rawEasing is Map
        ? CubicBezierEasing.fromJson(
            rawEasing.map((key, v) => MapEntry(key.toString(), v)),
          )
        : CubicBezierEasing.easeInOut;
    return Keyframe.checked(
      time.toDouble(),
      value.toDouble(),
      interpolation: interpolation,
      easing: easing,
    );
  }

  final double timeSeconds;
  final double value;
  final KeyframeInterpolation interpolation;
  final CubicBezierEasing easing;

  Keyframe copyWith({
    double? timeSeconds,
    double? value,
    KeyframeInterpolation? interpolation,
    CubicBezierEasing? easing,
  }) =>
      Keyframe.checked(
        timeSeconds ?? this.timeSeconds,
        value ?? this.value,
        interpolation: interpolation ?? this.interpolation,
        easing: easing ?? this.easing,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'time': timeSeconds,
        'value': value,
        'interpolation': interpolation.name,
        'easing': easing.toJson(),
      };

  @override
  bool operator ==(Object other) =>
      other is Keyframe &&
      other.timeSeconds == timeSeconds &&
      other.value == value &&
      other.interpolation == interpolation &&
      other.easing == easing;

  @override
  int get hashCode => Object.hash(timeSeconds, value, interpolation, easing);

  @override
  String toString() =>
      'Keyframe(${timeSeconds}s, $value, ${interpolation.name})';
}

/// Sorted, immutable list of keyframes for one property.
///
/// Evaluation clamps outside the keyframed range (holds the first/last
/// value) — the editor never extrapolates a property past its keys.
class KeyframeTrack {
  KeyframeTrack(List<Keyframe> keyframes)
      : keyframes = List<Keyframe>.unmodifiable(_validated(keyframes));

  factory KeyframeTrack.fromJson(List<Object?> json) => KeyframeTrack(
        json.map((raw) {
          if (raw is! Map) {
            throw FormatException('keyframe must be an object, got $raw');
          }
          return Keyframe.fromJson(
            raw.map((key, value) => MapEntry(key.toString(), value)),
          );
        }).toList(),
      );

  final List<Keyframe> keyframes;

  static List<Keyframe> _validated(List<Keyframe> keyframes) {
    if (keyframes.isEmpty) {
      throw ArgumentError('keyframe track needs at least one keyframe');
    }
    final sorted = List<Keyframe>.of(keyframes)
      ..sort((a, b) => a.timeSeconds.compareTo(b.timeSeconds));
    for (var i = 0; i < sorted.length; i++) {
      Keyframe.checked(
        sorted[i].timeSeconds,
        sorted[i].value,
        interpolation: sorted[i].interpolation,
        easing: sorted[i].easing,
      );
      if (i > 0 && sorted[i].timeSeconds == sorted[i - 1].timeSeconds) {
        throw ArgumentError(
          'duplicate keyframe time ${sorted[i].timeSeconds}s',
        );
      }
    }
    return sorted;
  }

  double get startTime => keyframes.first.timeSeconds;
  double get endTime => keyframes.last.timeSeconds;

  /// Index of the segment containing [timeSeconds]: the keyframe at or
  /// before it, or -1 before the first keyframe / last index after the
  /// final keyframe. Graph editors use this for segment selection.
  int segmentIndexAt(double timeSeconds) {
    if (timeSeconds < startTime) return -1;
    for (var i = keyframes.length - 1; i >= 0; i--) {
      if (timeSeconds >= keyframes[i].timeSeconds) return i;
    }
    return -1;
  }

  /// Value at [timeSeconds] (clamped to the keyframed range).
  double evaluate(double timeSeconds) {
    if (!timeSeconds.isFinite) {
      throw ArgumentError.value(timeSeconds, 'timeSeconds', 'must be finite');
    }
    if (timeSeconds <= startTime) return keyframes.first.value;
    if (timeSeconds >= endTime) return keyframes.last.value;
    final i = segmentIndexAt(timeSeconds);
    final a = keyframes[i];
    final b = keyframes[i + 1];
    final progress =
        (timeSeconds - a.timeSeconds) / (b.timeSeconds - a.timeSeconds);
    final eased = switch (a.interpolation) {
      KeyframeInterpolation.hold => 0.0,
      KeyframeInterpolation.linear => progress,
      KeyframeInterpolation.bezier => a.easing.evaluate(progress),
      KeyframeInterpolation.easeIn => progress * progress,
      KeyframeInterpolation.easeOut => 1 - (1 - progress) * (1 - progress),
      KeyframeInterpolation.easeInOut => progress < 0.5
          ? 2 * progress * progress
          : 1 - ((-2 * progress + 2) * (-2 * progress + 2)) / 2,
    };
    return a.value + (b.value - a.value) * eased;
  }

  /// Velocity (value-units per second) at [timeSeconds] — what the graph
  /// editor's slope readout and motion-blur estimation need. Zero outside
  /// the keyframed range and on hold segments.
  double evaluateDerivative(double timeSeconds) {
    if (!timeSeconds.isFinite) {
      throw ArgumentError.value(timeSeconds, 'timeSeconds', 'must be finite');
    }
    if (timeSeconds < startTime || timeSeconds >= endTime) return 0;
    final i = segmentIndexAt(timeSeconds);
    final a = keyframes[i];
    final b = keyframes[i + 1];
    final span = b.timeSeconds - a.timeSeconds;
    final progress = (timeSeconds - a.timeSeconds) / span;
    final slope = switch (a.interpolation) {
      KeyframeInterpolation.hold => 0.0,
      KeyframeInterpolation.linear => 1.0,
      KeyframeInterpolation.bezier => a.easing.derivative(progress),
      KeyframeInterpolation.easeIn => 2 * progress,
      KeyframeInterpolation.easeOut => 2 * (1 - progress),
      KeyframeInterpolation.easeInOut =>
        progress < 0.5 ? 4 * progress : 4 * (1 - progress),
    };
    return (b.value - a.value) * slope / span;
  }

  /// Evenly spaced samples for drawing the graph curve, endpoints
  /// inclusive. [steps] is the number of intervals (>= 1).
  List<double> sample(double fromSeconds, double toSeconds, int steps) {
    if (steps < 1) {
      throw ArgumentError.value(steps, 'steps', 'must be >= 1');
    }
    if (!fromSeconds.isFinite ||
        !toSeconds.isFinite ||
        toSeconds < fromSeconds) {
      throw ArgumentError('sample range must be finite and increasing');
    }
    return List<double>.generate(
      steps + 1,
      (i) => evaluate(fromSeconds + (toSeconds - fromSeconds) * i / steps),
    );
  }

  /// Copy with [keyframe] inserted, replacing any key at the same time.
  KeyframeTrack withKeyframe(Keyframe keyframe) => KeyframeTrack(<Keyframe>[
        for (final existing in keyframes)
          if (existing.timeSeconds != keyframe.timeSeconds) existing,
        keyframe,
      ]);

  /// Copy without the key at [timeSeconds]; refuses to empty the track.
  KeyframeTrack withoutKeyframe(double timeSeconds) {
    final kept =
        keyframes.where((key) => key.timeSeconds != timeSeconds).toList();
    if (kept.isEmpty) {
      throw ArgumentError('cannot remove the last keyframe');
    }
    return KeyframeTrack(kept);
  }

  /// Copy with the key at [fromSeconds] moved to [toSeconds]
  /// (dragging in the graph editor); value/easing are preserved.
  KeyframeTrack moveKeyframe(double fromSeconds, double toSeconds) {
    final index = keyframes.indexWhere((key) => key.timeSeconds == fromSeconds);
    if (index < 0) {
      throw ArgumentError.value(
        fromSeconds,
        'fromSeconds',
        'no keyframe there',
      );
    }
    final moved = keyframes[index].copyWith(timeSeconds: toSeconds);
    return KeyframeTrack(<Keyframe>[
      for (var i = 0; i < keyframes.length; i++)
        if (i != index && keyframes[i].timeSeconds != toSeconds) keyframes[i],
      moved,
    ]);
  }

  List<Object?> toJson() =>
      keyframes.map((keyframe) => keyframe.toJson()).toList();

  @override
  bool operator ==(Object other) =>
      other is KeyframeTrack &&
      other.keyframes.length == keyframes.length &&
      List.generate(
        keyframes.length,
        (i) => keyframes[i] == other.keyframes[i],
      ).every((equal) => equal);

  @override
  int get hashCode => Object.hashAll(keyframes);

  @override
  String toString() => 'KeyframeTrack($keyframes)';
}

/// The standard layer-property tracks bundled: any track may be absent,
/// in which case that property holds its identity value.
class TransformKeyframeTracks {
  const TransformKeyframeTracks({
    this.offsetX,
    this.offsetY,
    this.scale,
    this.rotationDegrees,
    this.opacity,
    this.blurSigma,
  });

  factory TransformKeyframeTracks.fromJson(Map<String, Object?> json) {
    KeyframeTrack? read(String key) {
      final raw = json[key];
      if (raw == null) return null;
      if (raw is! List) {
        throw FormatException('track $key must be a list, got $raw');
      }
      return KeyframeTrack.fromJson(raw);
    }

    return TransformKeyframeTracks(
      offsetX: read('offsetX'),
      offsetY: read('offsetY'),
      scale: read('scale'),
      rotationDegrees: read('rotationDegrees'),
      opacity: read('opacity'),
      blurSigma: read('blurSigma'),
    );
  }

  final KeyframeTrack? offsetX;
  final KeyframeTrack? offsetY;
  final KeyframeTrack? scale;
  final KeyframeTrack? rotationDegrees;
  final KeyframeTrack? opacity;
  final KeyframeTrack? blurSigma;

  bool get isEmpty =>
      offsetX == null &&
      offsetY == null &&
      scale == null &&
      rotationDegrees == null &&
      opacity == null &&
      blurSigma == null;

  /// Layer state at [timeSeconds]; opacity/scale/blur are clamped to
  /// renderable ranges (a bezier overshoot must not invert the layer).
  TransformState evaluate(double timeSeconds) {
    final rawScale = scale?.evaluate(timeSeconds) ?? 1;
    return TransformState(
      offsetX: offsetX?.evaluate(timeSeconds) ?? 0,
      offsetY: offsetY?.evaluate(timeSeconds) ?? 0,
      scale: rawScale < 0.001 ? 0.001 : rawScale,
      rotationDegrees: rotationDegrees?.evaluate(timeSeconds) ?? 0,
      opacity: (opacity?.evaluate(timeSeconds) ?? 1).clamp(0.0, 1.0),
      blurSigma: (blurSigma?.evaluate(timeSeconds) ?? 0).clamp(
        0.0,
        double.infinity,
      ),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        if (offsetX != null) 'offsetX': offsetX!.toJson(),
        if (offsetY != null) 'offsetY': offsetY!.toJson(),
        if (scale != null) 'scale': scale!.toJson(),
        if (rotationDegrees != null)
          'rotationDegrees': rotationDegrees!.toJson(),
        if (opacity != null) 'opacity': opacity!.toJson(),
        if (blurSigma != null) 'blurSigma': blurSigma!.toJson(),
      };

  @override
  bool operator ==(Object other) =>
      other is TransformKeyframeTracks &&
      other.offsetX == offsetX &&
      other.offsetY == offsetY &&
      other.scale == scale &&
      other.rotationDegrees == rotationDegrees &&
      other.opacity == opacity &&
      other.blurSigma == blurSigma;

  @override
  int get hashCode =>
      Object.hash(offsetX, offsetY, scale, rotationDegrees, opacity, blurSigma);
}
