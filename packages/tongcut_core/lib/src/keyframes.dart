import 'equality.dart';
import 'json_helpers.dart';

/// A clip property that can be animated with keyframes.
///
/// Positions are normalized canvas coordinates: (0, 0) is canvas centre,
/// ±0.5 is the canvas edge on that axis. [scale] is a multiplier on the
/// clip's fitted size, [rotation] is degrees clockwise, [opacity] is
/// 0..1, [volume] is a linear gain (1.0 = source level, up to 4.0 boost).
///
/// Effect-parameter properties (keyframe-depth slice): [blur] is the
/// Gaussian sigma in pixels (0..50), [denoise] the nlmeans strength
/// (0..30), [brightness]/[contrast]/[saturation] the colour-grade
/// adjustment sliders (-100..100, 0 = identity, same units as the
/// Filters panel), and [effectOpacity] the opacity of the clip's
/// effect stack (0..1; on an effect-range / adjustment-layer clip it
/// fades the whole range effect / layer grade). A present track
/// overrides the corresponding static value (blurSigma / denoise clip
/// properties, grade adjustment sliders) at every time, exactly like
/// a transform track overrides its base value.
enum KeyframeProperty {
  positionX,
  positionY,
  scale,
  rotation,
  opacity,
  volume,
  blur,
  denoise,
  brightness,
  contrast,
  saturation,
  effectOpacity,
}

/// Effect-parameter properties, in editor display order.
const List<KeyframeProperty> effectKeyframeProperties = [
  KeyframeProperty.blur,
  KeyframeProperty.denoise,
  KeyframeProperty.brightness,
  KeyframeProperty.contrast,
  KeyframeProperty.saturation,
  KeyframeProperty.effectOpacity,
];

/// Default (un-keyframed) value for each [KeyframeProperty].
const Map<KeyframeProperty, double> keyframePropertyDefaults = {
  KeyframeProperty.positionX: 0.0,
  KeyframeProperty.positionY: 0.0,
  KeyframeProperty.scale: 1.0,
  KeyframeProperty.rotation: 0.0,
  KeyframeProperty.opacity: 1.0,
  KeyframeProperty.volume: 1.0,
  KeyframeProperty.blur: 0.0,
  KeyframeProperty.denoise: 0.0,
  KeyframeProperty.brightness: 0.0,
  KeyframeProperty.contrast: 0.0,
  KeyframeProperty.saturation: 0.0,
  KeyframeProperty.effectOpacity: 1.0,
};

/// Validates a value for [property]; throws [ArgumentError] if out of range.
///
/// Shared by clip base values and keyframes so the two can never disagree
/// about what is legal.
void validatePropertyValue(KeyframeProperty property, double value) {
  if (value.isNaN || value.isInfinite) {
    throw ArgumentError.value(
      value,
      property.name,
      'Property value must be finite',
    );
  }
  switch (property) {
    case KeyframeProperty.opacity:
      if (value < 0 || value > 1) {
        throw ArgumentError.value(value, 'opacity', 'Must be within 0..1');
      }
    case KeyframeProperty.volume:
      if (value < 0 || value > 4) {
        throw ArgumentError.value(value, 'volume', 'Must be within 0..4');
      }
    case KeyframeProperty.scale:
      if (value <= 0) {
        throw ArgumentError.value(value, 'scale', 'Must be positive');
      }
    case KeyframeProperty.blur:
      if (value < 0 || value > 50) {
        throw ArgumentError.value(value, 'blur', 'Must be within 0..50');
      }
    case KeyframeProperty.denoise:
      if (value < 0 || value > 30) {
        throw ArgumentError.value(value, 'denoise', 'Must be within 0..30');
      }
    case KeyframeProperty.brightness:
    case KeyframeProperty.contrast:
    case KeyframeProperty.saturation:
      if (value < -100 || value > 100) {
        throw ArgumentError.value(
          value,
          property.name,
          'Must be within -100..100',
        );
      }
    case KeyframeProperty.effectOpacity:
      if (value < 0 || value > 1) {
        throw ArgumentError.value(
          value,
          'effectOpacity',
          'Must be within 0..1',
        );
      }
    case KeyframeProperty.positionX:
    case KeyframeProperty.positionY:
    case KeyframeProperty.rotation:
      break; // Any finite value is legal.
  }
}

/// Interpolation curve for the segment *after* a keyframe.
///
/// All curves are monotonic on [0, 1] with f(0)=0 and f(1)=1, except
/// [hold], which keeps the left value until the next keyframe.
enum Easing { linear, easeIn, easeOut, easeInOut, hold }

/// Applies [easing] to normalized segment progress [t] (clamped to 0..1).
double applyEasing(Easing easing, double t) {
  final x = t.clamp(0.0, 1.0);
  switch (easing) {
    case Easing.linear:
      return x;
    case Easing.easeIn:
      return x * x;
    case Easing.easeOut:
      return 1 - (1 - x) * (1 - x);
    case Easing.easeInOut:
      return x < 0.5 ? 2 * x * x : 1 - ((-2 * x + 2) * (-2 * x + 2)) / 2;
    case Easing.hold:
      return x >= 1 ? 1.0 : 0.0;
  }
}

/// One keyframe: a [value] at a clip-local [time].
///
/// [easingToNext] shapes interpolation from this keyframe to the next one;
/// it has no effect on the last keyframe of a track.
class Keyframe {
  /// Creates a keyframe. [time] is clip-local and must not be negative.
  Keyframe({
    required this.time,
    required this.value,
    this.easingToNext = Easing.linear,
  }) {
    if (time.isNegative) {
      throw ArgumentError.value(time, 'time', 'Keyframe time must be >= 0');
    }
    if (value.isNaN || value.isInfinite) {
      throw ArgumentError.value(value, 'value', 'Must be finite');
    }
  }

  /// Clip-local time of this keyframe.
  final Duration time;

  /// Property value at [time].
  final double value;

  /// Curve used between this keyframe and the next.
  final Easing easingToNext;

  /// Returns a copy with the given fields replaced.
  Keyframe copyWith({Duration? time, double? value, Easing? easingToNext}) {
    return Keyframe(
      time: time ?? this.time,
      value: value ?? this.value,
      easingToNext: easingToNext ?? this.easingToNext,
    );
  }

  /// Serializes to the `.tongcut` JSON shape (schema v1).
  Map<String, Object?> toJson() => {
    'timeUs': time.inMicroseconds,
    'value': value,
    'easingToNext': easingToNext.name,
  };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory Keyframe.fromJson(Map<String, Object?> json) {
    return Keyframe(
      time: asDuration(json['timeUs'], 'keyframe.timeUs'),
      value: asDouble(json['value'], 'keyframe.value'),
      easingToNext: json['easingToNext'] == null
          ? Easing.linear
          : asEnum(
              Easing.values,
              json['easingToNext'],
              'keyframe.easingToNext',
            ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Keyframe &&
      other.time == time &&
      other.value == value &&
      other.easingToNext == easingToNext;

  @override
  int get hashCode => Object.hash(time, value, easingToNext);

  @override
  String toString() =>
      'Keyframe(${time.inMilliseconds}ms, $value, ${easingToNext.name})';
}

/// The keyframes animating one [KeyframeProperty] of one clip.
///
/// Immutable and always sorted by time with unique times: [upsert] replaces
/// an existing keyframe at the same time instead of duplicating it.
class KeyframeTrack {
  /// Creates a track, sorting [keyframes] and validating values.
  ///
  /// Throws [ArgumentError] on duplicate keyframe times or out-of-range
  /// values for [property].
  KeyframeTrack(this.property, [Iterable<Keyframe> keyframes = const []])
    : keyframes = List.unmodifiable(_sortedChecked(property, keyframes));

  static List<Keyframe> _sortedChecked(
    KeyframeProperty property,
    Iterable<Keyframe> keyframes,
  ) {
    final sorted = keyframes.toList()..sort((a, b) => a.time.compareTo(b.time));
    for (var i = 0; i < sorted.length; i++) {
      validatePropertyValue(property, sorted[i].value);
      if (i > 0 && sorted[i].time == sorted[i - 1].time) {
        throw ArgumentError(
          'Duplicate keyframe time ${sorted[i].time} for ${property.name}',
        );
      }
    }
    return sorted;
  }

  /// Which clip property this track animates.
  final KeyframeProperty property;

  /// Keyframes sorted by time, unmodifiable.
  final List<Keyframe> keyframes;

  /// True when the track animates nothing (base value applies).
  bool get isEmpty => keyframes.isEmpty;

  /// True when the track has at least one keyframe.
  bool get isNotEmpty => keyframes.isNotEmpty;

  /// The keyframe exactly at [time], or null.
  Keyframe? keyframeAt(Duration time) {
    for (final kf in keyframes) {
      if (kf.time == time) return kf;
      if (kf.time > time) return null;
    }
    return null;
  }

  /// Interpolated value at clip-local [time].
  ///
  /// Before the first keyframe the first value holds; after the last
  /// keyframe the last value holds. An empty track returns [fallback]
  /// (the clip's base value).
  double valueAt(Duration time, {required double fallback}) {
    if (keyframes.isEmpty) return fallback;
    if (time <= keyframes.first.time) return keyframes.first.value;
    if (time >= keyframes.last.time) return keyframes.last.value;
    for (var i = 0; i < keyframes.length - 1; i++) {
      final left = keyframes[i];
      final right = keyframes[i + 1];
      if (time >= left.time && time <= right.time) {
        if (time == left.time) return left.value;
        if (time == right.time) return right.value;
        final spanUs = (right.time - left.time).inMicroseconds;
        final t = (time - left.time).inMicroseconds / spanUs;
        final eased = applyEasing(left.easingToNext, t);
        return left.value + (right.value - left.value) * eased;
      }
    }
    return keyframes.last.value; // Unreachable given the guards above.
  }

  /// Easing of the segment containing [time] (linear outside all segments).
  Easing easingAt(Duration time) {
    for (var i = 0; i < keyframes.length - 1; i++) {
      if (time >= keyframes[i].time && time < keyframes[i + 1].time) {
        return keyframes[i].easingToNext;
      }
    }
    return Easing.linear;
  }

  /// Returns a track with [keyframe] inserted, replacing any keyframe at
  /// the same time.
  KeyframeTrack upsert(Keyframe keyframe) {
    return KeyframeTrack(property, [
      for (final kf in keyframes)
        if (kf.time != keyframe.time) kf,
      keyframe,
    ]);
  }

  /// Returns a track without the keyframe at [time] (no-op if absent).
  KeyframeTrack removeAt(Duration time) {
    return KeyframeTrack(property, keyframes.where((kf) => kf.time != time));
  }

  /// Returns the sub-track covering clip-local `[from, from + length]`,
  /// rebased so [from] becomes zero.
  ///
  /// Used by split/trim so animation survives edits: boundary keyframes
  /// are synthesized with the interpolated value when the window edge cuts
  /// through a segment (or outside the keyframed range), preserving the
  /// visible animation. The synthesized start keyframe inherits the
  /// easing of the segment it was cut from; this is an approximation of
  /// the original curve on the remaining segment, exact at both ends.
  /// [from] may be negative (extending a clip's head): existing
  /// keyframes shift right and the held first value fills the new head.
  KeyframeTrack window(Duration from, Duration length) {
    if (isEmpty) return this;
    if (length.isNegative) {
      throw ArgumentError('window(from: $from, length: $length) is invalid');
    }
    final end = from + length;
    final result = <Keyframe>[];
    final fallback = keyframePropertyDefaults[property]!;
    if (keyframeAt(from) == null) {
      result.add(
        Keyframe(
          time: Duration.zero,
          value: valueAt(from, fallback: fallback),
          easingToNext: easingAt(from),
        ),
      );
    }
    for (final kf in keyframes) {
      if (kf.time >= from && kf.time <= end) {
        result.add(kf.copyWith(time: kf.time - from));
      }
    }
    if (keyframeAt(end) == null && length > Duration.zero) {
      result.add(
        Keyframe(
          time: length,
          value: valueAt(end, fallback: fallback),
        ),
      );
    }
    return KeyframeTrack(property, result);
  }

  /// Serializes to the `.tongcut` JSON shape (schema v1).
  Map<String, Object?> toJson() => {
    'property': property.name,
    'keyframes': [for (final kf in keyframes) kf.toJson()],
  };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory KeyframeTrack.fromJson(Map<String, Object?> json) {
    final property = asEnum(
      KeyframeProperty.values,
      json['property'],
      'keyframeTrack.property',
    );
    return KeyframeTrack(property, [
      for (final raw in asList(json['keyframes'], 'keyframeTrack.keyframes'))
        Keyframe.fromJson(asMap(raw, 'keyframeTrack.keyframes[]')),
    ]);
  }

  @override
  bool operator ==(Object other) =>
      other is KeyframeTrack &&
      other.property == property &&
      listEquals(other.keyframes, keyframes);

  @override
  int get hashCode => Object.hash(property, Object.hashAll(keyframes));

  @override
  String toString() => 'KeyframeTrack(${property.name}, $keyframes)';
}
