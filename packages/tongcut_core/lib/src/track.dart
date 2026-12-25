import 'clip.dart';
import 'equality.dart';
import 'json_helpers.dart';

/// The kind of layer a [Track] holds.
///
/// Order in the timeline's track list is paint order for visual tracks
/// (first = bottom). Audio/caption/effect tracks do not paint.
enum TrackType {
  /// Main video/photo layer.
  video,

  /// Overlay video/photo (picture-in-picture etc.).
  overlay,

  /// Text layers.
  text,

  /// Sticker layers.
  sticker,

  /// Music / voiceover / sound effects.
  audio,

  /// Manual captions now; auto captions later via the AI hook.
  caption,

  /// Effect / adjustment layer spanning a time range.
  effect,
}

/// One immutable track: an ordered, non-overlapping list of clips.
///
/// Clips are stored sorted by [Clip.start]; touching clips
/// (`a.end == b.start`) are fine, overlapping clips are rejected in the
/// constructor so an invalid track can never exist. Gaps are allowed.
class Track {
  /// Creates a track, sorting and validating [clips].
  Track({
    required this.id,
    required this.type,
    this.name = '',
    Iterable<Clip> clips = const [],
    this.muted = false,
    this.solo = false,
    this.locked = false,
    this.hidden = false,
  }) : clips = List.unmodifiable(_sortedChecked(id, clips)) {
    if (id.isEmpty) throw ArgumentError.value(id, 'id', 'Must not be empty');
  }

  static List<Clip> _sortedChecked(String trackId, Iterable<Clip> clips) {
    final sorted = clips.toList()..sort((a, b) => a.start.compareTo(b.start));
    final seen = <String>{};
    for (var i = 0; i < sorted.length; i++) {
      if (!seen.add(sorted[i].id)) {
        throw ArgumentError(
          'Duplicate clip id "${sorted[i].id}" on track "$trackId"',
        );
      }
      if (i > 0 && sorted[i].start < sorted[i - 1].end) {
        throw ArgumentError(
          'Clips "${sorted[i - 1].id}" and "${sorted[i].id}" overlap '
          'on track "$trackId"',
        );
      }
    }
    return sorted;
  }

  /// Unique within the timeline.
  final String id;

  /// Layer kind.
  final TrackType type;

  /// Display name (empty = UI shows a default per [type]).
  final String name;

  /// Clips sorted by start, non-overlapping, unmodifiable.
  final List<Clip> clips;

  /// Audio tracks: silenced in preview/export.
  final bool muted;

  /// Audio tracks: when any track is solo, only solo tracks play.
  final bool solo;

  /// Locked tracks reject clip edits at the timeline level.
  final bool locked;

  /// Visual tracks: not painted (still present in the project).
  final bool hidden;

  /// End of the last clip, or zero when empty.
  Duration get duration => clips.isEmpty ? Duration.zero : clips.last.end;

  /// True when the track holds no clips.
  bool get isEmpty => clips.isEmpty;

  /// The clip with [clipId], or null.
  Clip? clipById(String clipId) {
    for (final clip in clips) {
      if (clip.id == clipId) return clip;
    }
    return null;
  }

  /// The clip covering timeline [time] (`start <= time < end`), or null.
  Clip? clipAt(Duration time) {
    for (final clip in clips) {
      if (clip.containsTime(time)) return clip;
      if (clip.start > time) return null;
    }
    return null;
  }

  /// True if [candidate] would overlap an existing clip
  /// (ignoring the clip with [ignoreClipId], for moves/trims).
  bool overlaps(Clip candidate, {String? ignoreClipId}) {
    for (final clip in clips) {
      if (clip.id == ignoreClipId) continue;
      if (candidate.start < clip.end && clip.start < candidate.end) {
        return true;
      }
    }
    return false;
  }

  /// Returns a copy with the given fields replaced.
  Track copyWith({
    String? id,
    TrackType? type,
    String? name,
    Iterable<Clip>? clips,
    bool? muted,
    bool? solo,
    bool? locked,
    bool? hidden,
  }) {
    return Track(
      id: id ?? this.id,
      type: type ?? this.type,
      name: name ?? this.name,
      clips: clips ?? this.clips,
      muted: muted ?? this.muted,
      solo: solo ?? this.solo,
      locked: locked ?? this.locked,
      hidden: hidden ?? this.hidden,
    );
  }

  /// Serializes to the `.tongcut` JSON shape (schema v1).
  Map<String, Object?> toJson() => {
        'id': id,
        'type': type.name,
        'name': name,
        'muted': muted,
        'solo': solo,
        'locked': locked,
        'hidden': hidden,
        'clips': [for (final clip in clips) clip.toJson()],
      };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory Track.fromJson(Map<String, Object?> json) {
    return Track(
      id: asString(json['id'], 'track.id'),
      type: asEnum(TrackType.values, json['type'], 'track.type'),
      name: json['name'] == null ? '' : asString(json['name'], 'track.name'),
      muted: asBool(json['muted'], 'track.muted', fallback: false),
      solo: asBool(json['solo'], 'track.solo', fallback: false),
      locked: asBool(json['locked'], 'track.locked', fallback: false),
      hidden: asBool(json['hidden'], 'track.hidden', fallback: false),
      clips: [
        for (final raw in asList(json['clips'] ?? const [], 'track.clips'))
          Clip.fromJson(asMap(raw, 'track.clips[]')),
      ],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Track &&
      other.id == id &&
      other.type == type &&
      other.name == name &&
      other.muted == muted &&
      other.solo == solo &&
      other.locked == locked &&
      other.hidden == hidden &&
      listEquals(other.clips, clips);

  @override
  int get hashCode => Object.hash(
        id,
        type,
        name,
        muted,
        solo,
        locked,
        hidden,
        Object.hashAll(clips),
      );

  @override
  String toString() => 'Track($id, ${type.name}, ${clips.length} clips'
      '${locked ? ', locked' : ''})';
}
