import 'equality.dart';
import 'json_helpers.dart';
import 'keyframes.dart';

/// Minimum / maximum playback speed (blueprint: 0.1x–100x).
const double minClipSpeed = 0.1;
const double maxClipSpeed = 100.0;

/// One immutable clip on a track.
///
/// A clip occupies `[start, start + duration]` on the timeline and reads
/// source media from [sourceIn] at [speed]x, so it consumes
/// `duration * speed` of source (except freeze frames, which hold one
/// source instant). Text/sticker/caption/effect clips have no [mediaId]
/// and carry their content in [text] / [properties].
///
/// Every edit returns a new clip; nothing here mutates. Timeline-level
/// rules (overlap, locked tracks) live in `Timeline`, not here.
class Clip {
  /// Creates a clip, validating ranges.
  ///
  /// [baseValues] overrides [keyframePropertyDefaults] per property;
  /// [keyframeTracks] animates properties over clip-local time.
  /// [properties] is a JSON-safe bag for feature data owned by later
  /// slices (text style, filter params, mask shape, ...); core only
  /// guarantees it round-trips through the project format.
  Clip({
    required this.id,
    required this.start,
    required this.duration,
    this.mediaId,
    this.label = '',
    this.sourceIn = Duration.zero,
    this.speed = 1.0,
    this.reversed = false,
    this.freezeFrame = false,
    this.text,
    Map<KeyframeProperty, double> baseValues = const {},
    Iterable<KeyframeTrack> keyframeTracks = const [],
    Map<String, Object?> properties = const {},
  })  : baseValues = Map.unmodifiable({
          ...keyframePropertyDefaults,
          ...baseValues,
        }),
        keyframeTracks = Map.unmodifiable({
          for (final track in keyframeTracks) track.property: track,
        }),
        properties = Map.unmodifiable(properties) {
    if (id.isEmpty) throw ArgumentError.value(id, 'id', 'Must not be empty');
    if (start.isNegative) {
      throw ArgumentError.value(start, 'start', 'Must be >= 0');
    }
    if (duration <= Duration.zero) {
      throw ArgumentError.value(duration, 'duration', 'Must be > 0');
    }
    if (sourceIn.isNegative) {
      throw ArgumentError.value(sourceIn, 'sourceIn', 'Must be >= 0');
    }
    validateSpeed(speed);
    for (final entry in this.baseValues.entries) {
      validatePropertyValue(entry.key, entry.value);
    }
    for (final track in this.keyframeTracks.values) {
      for (final kf in track.keyframes) {
        if (kf.time > duration) {
          throw ArgumentError(
            'Keyframe at ${kf.time} is beyond clip duration $duration '
            '(${track.property.name})',
          );
        }
      }
    }
  }

  /// Validates a playback speed against [minClipSpeed]..[maxClipSpeed].
  static void validateSpeed(double speed) {
    if (speed.isNaN ||
        speed.isInfinite ||
        speed < minClipSpeed ||
        speed > maxClipSpeed) {
      throw ArgumentError.value(
        speed,
        'speed',
        'Must be within $minClipSpeed..$maxClipSpeed',
      );
    }
  }

  /// Unique within the project.
  final String id;

  /// Timeline position of the clip's first frame.
  final Duration start;

  /// Timeline length of the clip. Always > 0.
  final Duration duration;

  /// Referenced media asset id, or null for generated clips
  /// (text/sticker/caption/effect).
  final String? mediaId;

  /// Display name shown on the timeline.
  final String label;

  /// Source-media offset where playback begins.
  final Duration sourceIn;

  /// Playback speed multiplier, [minClipSpeed]..[maxClipSpeed].
  final double speed;

  /// Play source backwards (render-layer concern; model flag only).
  final bool reversed;

  /// Hold the single frame at [sourceIn] for the whole [duration].
  final bool freezeFrame;

  /// Text content for text/caption clips, else null.
  final String? text;

  /// Base value per property (complete map; defaults filled in).
  final Map<KeyframeProperty, double> baseValues;

  /// Animation tracks by property (only animated properties present).
  final Map<KeyframeProperty, KeyframeTrack> keyframeTracks;

  /// JSON-safe feature data owned by later slices. Unmodifiable.
  final Map<String, Object?> properties;

  /// Timeline position just past the clip's last frame.
  Duration get end => start + duration;

  /// Source media consumed: `duration * speed`, zero for freeze frames.
  Duration get sourceDuration => freezeFrame
      ? Duration.zero
      : Duration(microseconds: (duration.inMicroseconds * speed).round());

  /// Source offset just past the last frame read.
  Duration get sourceOut => sourceIn + sourceDuration;

  /// True if timeline [time] falls inside `[start, end)`.
  bool containsTime(Duration time) => time >= start && time < end;

  /// Value of [property] at clip-local [localTime], keyframes applied.
  double valueAt(KeyframeProperty property, Duration localTime) {
    final base = baseValues[property]!;
    final track = keyframeTracks[property];
    if (track == null) return base;
    return track.valueAt(localTime, fallback: base);
  }

  /// Value of [property] at timeline [time] (clamped into the clip).
  double valueAtTimelineTime(KeyframeProperty property, Duration time) {
    var local = time - start;
    if (local.isNegative) local = Duration.zero;
    if (local > duration) local = duration;
    return valueAt(property, local);
  }

  /// Returns a copy with the given fields replaced.
  ///
  /// Pass explicit null for [mediaId]/[text] to clear them.
  Clip copyWith({
    String? id,
    Duration? start,
    Duration? duration,
    Object? mediaId = unset,
    String? label,
    Duration? sourceIn,
    double? speed,
    bool? reversed,
    bool? freezeFrame,
    Object? text = unset,
    Map<KeyframeProperty, double>? baseValues,
    Iterable<KeyframeTrack>? keyframeTracks,
    Map<String, Object?>? properties,
  }) {
    return Clip(
      id: id ?? this.id,
      start: start ?? this.start,
      duration: duration ?? this.duration,
      mediaId: identical(mediaId, unset) ? this.mediaId : mediaId as String?,
      label: label ?? this.label,
      sourceIn: sourceIn ?? this.sourceIn,
      speed: speed ?? this.speed,
      reversed: reversed ?? this.reversed,
      freezeFrame: freezeFrame ?? this.freezeFrame,
      text: identical(text, unset) ? this.text : text as String?,
      baseValues: baseValues ?? this.baseValues,
      keyframeTracks: keyframeTracks ?? this.keyframeTracks.values,
      properties: properties ?? this.properties,
    );
  }

  /// Splits at clip-local [offset] into (left, right).
  ///
  /// [offset] must be strictly inside the clip — splitting at either
  /// boundary is an [ArgumentError], not a no-op, so UI bugs surface.
  /// The right half gets [newClipId], starts where the left ends, and
  /// its [sourceIn] advances by `offset * speed` (freeze frames keep
  /// the same source instant). Keyframe tracks are windowed so the
  /// animation is continuous across the cut.
  (Clip, Clip) splitAt(Duration offset, {required String newClipId}) {
    if (offset <= Duration.zero || offset >= duration) {
      throw ArgumentError.value(
        offset,
        'offset',
        'Split point must be strictly inside the clip (0..$duration)',
      );
    }
    final rightDuration = duration - offset;
    List<KeyframeTrack> windowed(Duration from, Duration length) => [
          for (final track in keyframeTracks.values)
            if (track.isNotEmpty) track.window(from, length),
        ];
    final left = copyWith(
      duration: offset,
      keyframeTracks: windowed(Duration.zero, offset),
    );
    // Reversed clips read [sourceIn, sourceOut] backwards: the left
    // half plays the *end* of the source window, the right half the
    // beginning, so each half keeps the window it actually shows.
    final leftClip = reversed && !freezeFrame
        ? left.copyWith(
            sourceIn: sourceIn +
                Duration(
                    microseconds:
                        (rightDuration.inMicroseconds * speed).round()),
          )
        : left;
    final right = copyWith(
      id: newClipId,
      start: start + offset,
      duration: rightDuration,
      sourceIn: freezeFrame
          ? sourceIn
          : reversed
              ? sourceIn
              : sourceIn +
                  Duration(
                      microseconds: (offset.inMicroseconds * speed).round()),
      keyframeTracks: windowed(offset, rightDuration),
    );
    return (leftClip, right);
  }

  /// Moves the clip's head by [delta] (positive = trim in, negative =
  /// extend left into earlier source).
  ///
  /// Throws [ArgumentError] if the result would have non-positive
  /// duration, start before zero, or need source before [sourceIn]
  /// reaches zero. Keyframes are re-windowed to the new range.
  Clip trimStart(Duration delta) {
    final newStart = start + delta;
    final newDuration = duration - delta;
    if (newDuration <= Duration.zero) {
      throw ArgumentError(
        'Trimming start by $delta leaves non-positive duration',
      );
    }
    if (newStart.isNegative) {
      throw ArgumentError('Trimming start by $delta moves clip before 0');
    }
    // Reversed: the head shows the end of the source window, so
    // trimming/extending the head moves sourceOut, not sourceIn.
    final newSourceIn = (freezeFrame || reversed)
        ? sourceIn
        : sourceIn +
            Duration(microseconds: (delta.inMicroseconds * speed).round());
    if (newSourceIn.isNegative) {
      throw ArgumentError(
        'Trimming start by $delta needs source before the media start',
      );
    }
    return copyWith(
      start: newStart,
      duration: newDuration,
      sourceIn: newSourceIn,
      keyframeTracks: [
        for (final track in keyframeTracks.values)
          if (track.isNotEmpty) track.window(delta, newDuration),
      ],
    );
  }

  /// Moves the clip's tail by [delta] (positive = extend, negative =
  /// trim in). Throws [ArgumentError] on non-positive duration.
  ///
  /// Extending past the source media end is allowed at model level —
  /// only the media layer knows the true source length; it clamps in UI.
  Clip trimEnd(Duration delta) {
    final newDuration = duration + delta;
    if (newDuration <= Duration.zero) {
      throw ArgumentError(
        'Trimming end by $delta leaves non-positive duration',
      );
    }
    // Reversed: the tail shows the start of the source window, so
    // trimming the tail advances sourceIn (extending rewinds it,
    // never before the media start).
    var newSourceIn = sourceIn;
    if (reversed && !freezeFrame) {
      newSourceIn = sourceIn -
          Duration(microseconds: (delta.inMicroseconds * speed).round());
      if (newSourceIn.isNegative) {
        throw ArgumentError(
          'Trimming end by $delta needs source before the media start',
        );
      }
    }
    return copyWith(
      duration: newDuration,
      sourceIn: newSourceIn,
      keyframeTracks: [
        for (final track in keyframeTracks.values)
          if (track.isNotEmpty) track.window(Duration.zero, newDuration),
      ],
    );
  }

  /// Changes playback speed.
  ///
  /// By default the consumed source range is preserved, so timeline
  /// [duration] scales inversely with speed. With
  /// [keepTimelineDuration] the clip keeps its timeline length and
  /// consumes more/less source instead. Freeze frames have no source
  /// range to preserve, so their duration never changes here.
  Clip withSpeed(double newSpeed, {bool keepTimelineDuration = false}) {
    validateSpeed(newSpeed);
    if (keepTimelineDuration || freezeFrame) {
      return copyWith(speed: newSpeed);
    }
    final consumedUs = duration.inMicroseconds * speed;
    final newDurationUs = (consumedUs / newSpeed).round();
    if (newDurationUs <= 0) {
      throw ArgumentError(
        'Speed $newSpeed would shrink clip duration to zero',
      );
    }
    final newDuration = Duration(microseconds: newDurationUs);
    return copyWith(
      speed: newSpeed,
      duration: newDuration,
      keyframeTracks: [
        for (final track in keyframeTracks.values)
          if (track.isNotEmpty) track.window(Duration.zero, newDuration),
      ],
    );
  }

  /// A copy with [newClipId], placed at [atStart] (default: right after
  /// this clip). Overlap checking is the timeline's job.
  Clip duplicate(String newClipId, {Duration? atStart}) {
    return copyWith(id: newClipId, start: atStart ?? end);
  }

  /// Returns a clip with [keyframe] upserted on [property]'s track.
  Clip upsertKeyframe(KeyframeProperty property, Keyframe keyframe) {
    if (keyframe.time > duration) {
      throw ArgumentError(
        'Keyframe at ${keyframe.time} is beyond clip duration $duration',
      );
    }
    final existing = keyframeTracks[property] ?? KeyframeTrack(property);
    return copyWith(keyframeTracks: [
      for (final track in keyframeTracks.values)
        if (track.property != property) track,
      existing.upsert(keyframe),
    ]);
  }

  /// Returns a clip without the keyframe at [time] on [property]
  /// (no-op if there is none; empty tracks are dropped).
  Clip removeKeyframe(KeyframeProperty property, Duration time) {
    final existing = keyframeTracks[property];
    if (existing == null) return this;
    final updated = existing.removeAt(time);
    return copyWith(keyframeTracks: [
      for (final track in keyframeTracks.values)
        if (track.property != property) track,
      if (updated.isNotEmpty) updated,
    ]);
  }

  /// Returns a clip with base [property] set to [value].
  Clip withBaseValue(KeyframeProperty property, double value) {
    validatePropertyValue(property, value);
    return copyWith(baseValues: {...baseValues, property: value});
  }

  /// Serializes to the `.tongcut` JSON shape (schema v1).
  Map<String, Object?> toJson() => {
        'id': id,
        'mediaId': mediaId,
        'label': label,
        'startUs': start.inMicroseconds,
        'durationUs': duration.inMicroseconds,
        'sourceInUs': sourceIn.inMicroseconds,
        'speed': speed,
        'reversed': reversed,
        'freezeFrame': freezeFrame,
        'text': text,
        'baseValues': {
          for (final e in baseValues.entries) e.key.name: e.value,
        },
        'keyframeTracks': [
          for (final track in keyframeTracks.values) track.toJson(),
        ],
        'properties': properties,
      };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory Clip.fromJson(Map<String, Object?> json) {
    final baseRaw = json['baseValues'] == null
        ? const <String, Object?>{}
        : asMap(json['baseValues'], 'clip.baseValues');
    final baseValues = <KeyframeProperty, double>{};
    for (final entry in baseRaw.entries) {
      final property = asEnum(
        KeyframeProperty.values,
        entry.key,
        'clip.baseValues key',
      );
      baseValues[property] =
          asDouble(entry.value, 'clip.baseValues.${entry.key}');
    }
    return Clip(
      id: asString(json['id'], 'clip.id'),
      mediaId: asNullableString(json['mediaId'], 'clip.mediaId'),
      label: json['label'] == null ? '' : asString(json['label'], 'clip.label'),
      start: asDuration(json['startUs'], 'clip.startUs'),
      duration: asDuration(json['durationUs'], 'clip.durationUs'),
      sourceIn: json['sourceInUs'] == null
          ? Duration.zero
          : asDuration(json['sourceInUs'], 'clip.sourceInUs'),
      speed: asDouble(json['speed'], 'clip.speed', fallback: 1.0),
      reversed: asBool(json['reversed'], 'clip.reversed', fallback: false),
      freezeFrame:
          asBool(json['freezeFrame'], 'clip.freezeFrame', fallback: false),
      text: asNullableString(json['text'], 'clip.text'),
      baseValues: baseValues,
      keyframeTracks: [
        for (final raw in asList(
            json['keyframeTracks'] ?? const [], 'clip.keyframeTracks'))
          KeyframeTrack.fromJson(asMap(raw, 'clip.keyframeTracks[]')),
      ],
      properties: json['properties'] == null
          ? const {}
          : asMap(json['properties'], 'clip.properties'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Clip &&
      other.id == id &&
      other.start == start &&
      other.duration == duration &&
      other.mediaId == mediaId &&
      other.label == label &&
      other.sourceIn == sourceIn &&
      other.speed == speed &&
      other.reversed == reversed &&
      other.freezeFrame == freezeFrame &&
      other.text == text &&
      mapEquals(other.baseValues, baseValues) &&
      mapEquals(other.keyframeTracks, keyframeTracks) &&
      mapEquals(other.properties, properties);

  @override
  int get hashCode => Object.hash(
        id,
        start,
        duration,
        mediaId,
        label,
        sourceIn,
        speed,
        reversed,
        freezeFrame,
        text,
        deepHash(baseValues.map((k, v) => MapEntry(k.name, v))),
        Object.hashAllUnordered(keyframeTracks.values),
        deepHash(properties),
      );

  @override
  String toString() =>
      'Clip($id, ${start.inMilliseconds}ms..${end.inMilliseconds}ms'
      '${mediaId == null ? '' : ', media: $mediaId'})';
}
