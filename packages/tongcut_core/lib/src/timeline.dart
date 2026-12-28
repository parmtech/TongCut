import 'clip.dart';
import 'equality.dart';
import 'json_helpers.dart';
import 'keyframes.dart';
import 'track.dart';
import 'transition.dart';

/// A named point on the timeline (chapter/beat marker).
class TimelineMarker {
  /// Creates a marker at timeline [time] (>= 0).
  TimelineMarker({
    required this.id,
    required this.time,
    this.label = '',
    this.colorArgb = 0xFFE8E277,
    this.kind = kindMarker,
  }) {
    if (id.isEmpty) throw ArgumentError.value(id, 'id', 'Must not be empty');
    if (time.isNegative) {
      throw ArgumentError.value(time, 'time', 'Must be >= 0');
    }
    if (kind != kindMarker && kind != kindBeat) {
      throw ArgumentError.value(kind, 'kind', 'Must be marker or beat');
    }
  }

  /// Ordinary named marker.
  static const String kindMarker = 'marker';

  /// Beat marker (placed manually or by classic-DSP beat
  /// detection, audio slice 3); rendered distinctly and used for
  /// snap-to-beat. Additive format field: old projects without it
  /// parse as [kindMarker].
  static const String kindBeat = 'beat';

  /// Unique within the timeline.
  final String id;

  /// Timeline position.
  final Duration time;

  /// Display label.
  final String label;

  /// ARGB marker colour (default: Matte Lemon, TongCut's brand colour).
  final int colorArgb;

  /// [kindMarker] or [kindBeat].
  final String kind;

  /// True for beat markers.
  bool get isBeat => kind == kindBeat;

  /// Returns a copy with the given fields replaced.
  TimelineMarker copyWith({
    String? id,
    Duration? time,
    String? label,
    int? colorArgb,
    String? kind,
  }) {
    return TimelineMarker(
      id: id ?? this.id,
      time: time ?? this.time,
      label: label ?? this.label,
      colorArgb: colorArgb ?? this.colorArgb,
      kind: kind ?? this.kind,
    );
  }

  /// Serializes to the `.tongcut` JSON shape (schema v1).
  Map<String, Object?> toJson() => {
    'id': id,
    'timeUs': time.inMicroseconds,
    'label': label,
    'colorArgb': colorArgb,
    // Omitted for ordinary markers so pre-beat-marker projects
    // round-trip byte-identically.
    if (kind != kindMarker) 'kind': kind,
  };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory TimelineMarker.fromJson(Map<String, Object?> json) {
    return TimelineMarker(
      id: asString(json['id'], 'marker.id'),
      time: asDuration(json['timeUs'], 'marker.timeUs'),
      label: json['label'] == null
          ? ''
          : asString(json['label'], 'marker.label'),
      colorArgb: asInt(
        json['colorArgb'],
        'marker.colorArgb',
        fallback: 0xFFE8E277,
      ),
      kind: json['kind'] == null
          ? kindMarker
          : asString(json['kind'], 'marker.kind'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TimelineMarker &&
      other.id == id &&
      other.time == time &&
      other.label == label &&
      other.colorArgb == colorArgb &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(id, time, label, colorArgb, kind);

  @override
  String toString() => 'TimelineMarker($id, ${time.inMilliseconds}ms)';
}

/// The immutable multi-track timeline and every edit operation on it.
///
/// All operations return a new [Timeline] and throw [ArgumentError] /
/// [StateError] with a human-readable reason when the edit is illegal
/// (overlap, locked track, split on a boundary, unknown id, ...).
/// Nothing is silently clamped or dropped — except transitions, which
/// are pruned when an edit makes them meaningless (a clip they joined
/// was deleted, moved away, or is no longer adjacent); see each method.
///
/// Invariants enforced by the constructor: unique track ids, globally
/// unique clip ids, unique transition/marker ids, transitions reference
/// existing clips. Adjacency of transition clips is enforced by
/// [addTransition] and re-checked after structural edits via pruning.
class Timeline {
  /// Creates a timeline, validating ids and transition references.
  Timeline({
    Iterable<Track> tracks = const [],
    Iterable<Transition> transitions = const [],
    Iterable<TimelineMarker> markers = const [],
  }) : tracks = List.unmodifiable(tracks),
       transitions = List.unmodifiable(transitions),
       markers = List.unmodifiable(
         markers.toList()..sort((a, b) => a.time.compareTo(b.time)),
       ) {
    final trackIds = <String>{};
    final clipIds = <String>{};
    for (final track in this.tracks) {
      if (!trackIds.add(track.id)) {
        throw ArgumentError('Duplicate track id "${track.id}"');
      }
      for (final clip in track.clips) {
        if (!clipIds.add(clip.id)) {
          throw ArgumentError('Duplicate clip id "${clip.id}" in timeline');
        }
      }
    }
    final transitionIds = <String>{};
    for (final transition in this.transitions) {
      if (!transitionIds.add(transition.id)) {
        throw ArgumentError('Duplicate transition id "${transition.id}"');
      }
      if (!clipIds.contains(transition.fromClipId) ||
          !clipIds.contains(transition.toClipId)) {
        throw ArgumentError(
          'Transition "${transition.id}" references a missing clip '
          '(${transition.fromClipId} -> ${transition.toClipId})',
        );
      }
    }
    final markerIds = <String>{};
    for (final marker in this.markers) {
      if (!markerIds.add(marker.id)) {
        throw ArgumentError('Duplicate marker id "${marker.id}"');
      }
    }
  }

  /// An empty timeline.
  factory Timeline.empty() => Timeline();

  /// Tracks in paint order (first = bottom). Unmodifiable.
  final List<Track> tracks;

  /// Transitions between adjacent clips. Unmodifiable.
  final List<Transition> transitions;

  /// Markers sorted by time. Unmodifiable.
  final List<TimelineMarker> markers;

  /// End of the longest track, or zero when empty.
  Duration get duration {
    var result = Duration.zero;
    for (final track in tracks) {
      if (track.duration > result) result = track.duration;
    }
    return result;
  }

  /// Total number of clips across all tracks.
  int get clipCount => tracks.fold(0, (sum, track) => sum + track.clips.length);

  /// The track with [trackId], or null.
  Track? trackById(String trackId) {
    for (final track in tracks) {
      if (track.id == trackId) return track;
    }
    return null;
  }

  /// Locates a clip: returns its track and the clip, or null.
  (Track, Clip)? locateClip(String clipId) {
    for (final track in tracks) {
      final clip = track.clipById(clipId);
      if (clip != null) return (track, clip);
    }
    return null;
  }

  /// The clip with [clipId] on any track, or null.
  Clip? clipById(String clipId) => locateClip(clipId)?.$2;

  /// All clip edge times plus marker times, sorted — snap targets.
  List<Duration> get snapPoints {
    final points = <Duration>{
      Duration.zero,
      for (final track in tracks)
        for (final clip in track.clips) ...[clip.start, clip.end],
      for (final marker in markers) marker.time,
    }.toList()..sort();
    return points;
  }

  /// Snaps [time] to the nearest snap point within [threshold]
  /// (magnet snapping); returns [time] unchanged when nothing is close.
  Duration snapTime(
    Duration time, {
    Duration threshold = const Duration(milliseconds: 120),
  }) {
    Duration? best;
    var bestDistance = threshold;
    for (final point in snapPoints) {
      final distance = (point - time).abs();
      if (distance <= bestDistance) {
        best = point;
        bestDistance = distance;
      }
    }
    return best ?? time;
  }

  // ---------------------------------------------------------------------
  // Track operations
  // ---------------------------------------------------------------------

  /// Appends [track] on top (end of paint order), or inserts at [index].
  Timeline addTrack(Track track, {int? index}) {
    if (trackById(track.id) != null) {
      throw ArgumentError('Track id "${track.id}" already exists');
    }
    final updated = [...tracks];
    if (index == null) {
      updated.add(track);
    } else {
      if (index < 0 || index > tracks.length) {
        throw RangeError.range(index, 0, tracks.length, 'index');
      }
      updated.insert(index, track);
    }
    return _rebuild(tracks: updated);
  }

  /// Removes a track and its clips; transitions touching those clips
  /// are pruned. Locked tracks refuse removal (unlock first).
  Timeline removeTrack(String trackId) {
    final track = _requireTrack(trackId);
    _requireUnlocked(track, 'remove track');
    return _rebuild(
      tracks: [
        for (final t in tracks)
          if (t.id != trackId) t,
      ],
    );
  }

  /// Moves a track to a new paint-order [newIndex].
  Timeline moveTrack(String trackId, int newIndex) {
    final track = _requireTrack(trackId);
    if (newIndex < 0 || newIndex >= tracks.length) {
      throw RangeError.range(newIndex, 0, tracks.length - 1, 'newIndex');
    }
    final updated = [...tracks]..remove(track);
    updated.insert(newIndex, track);
    return _rebuild(tracks: updated, pruneTransitions: false);
  }

  /// Replaces a track's flags/name (mute, solo, lock, hidden, name).
  ///
  /// This is the one edit allowed on a locked track — it is how you
  /// unlock it. Clip content cannot change through here: [update] must
  /// keep the same id, type and clips.
  Timeline updateTrack(Track updated) {
    final existing = _requireTrack(updated.id);
    if (updated.type != existing.type ||
        !listEquals(updated.clips, existing.clips)) {
      throw ArgumentError(
        'updateTrack may only change name/flags of "${updated.id}"; '
        'use clip operations for content',
      );
    }
    return _replaceTrack(updated, pruneTransitions: false);
  }

  // ---------------------------------------------------------------------
  // Clip operations
  // ---------------------------------------------------------------------

  /// Adds [clip] to a track. Throws on overlap, duplicate id, locked.
  Timeline addClip(String trackId, Clip clip) {
    final track = _requireTrack(trackId);
    _requireUnlocked(track, 'add clip');
    if (clipById(clip.id) != null) {
      throw ArgumentError('Clip id "${clip.id}" already exists');
    }
    if (track.overlaps(clip)) {
      throw ArgumentError(
        'Clip "${clip.id}" overlaps an existing clip on track "$trackId"',
      );
    }
    return _replaceTrack(track.copyWith(clips: [...track.clips, clip]));
  }

  /// Removes a clip. With [ripple], every later clip on the same track
  /// shifts left by the removed clip's duration, closing the gap it
  /// leaves (gaps before the removed clip are preserved), and
  /// markers follow: markers inside the removed clip are deleted
  /// with it, markers at/after its end shift left by its duration.
  /// Transitions touching the clip are pruned either way.
  Timeline removeClip(String clipId, {bool ripple = false}) {
    final (track, clip) = _requireClip(clipId);
    _requireUnlocked(track, 'remove clip');
    final remaining = <Clip>[];
    for (final candidate in track.clips) {
      if (candidate.id == clipId) continue;
      if (ripple && candidate.start >= clip.end) {
        remaining.add(
          candidate.copyWith(start: candidate.start - clip.duration),
        );
      } else {
        remaining.add(candidate);
      }
    }
    return _replaceTrack(
      track.copyWith(clips: remaining),
      markers: ripple
          ? _rippleMarkers(
              boundary: clip.end,
              shift: -clip.duration,
              removeFrom: clip.start,
              removeTo: clip.end,
            )
          : null,
    );
  }

  /// Splits a clip at timeline time [at]. The right half gets
  /// [newClipId]. [at] must be strictly inside the clip.
  ///
  /// Transitions are remapped: a transition *into* the split clip now
  /// targets its left half; a transition *out of* it now leaves from
  /// its right half.
  Timeline splitClip(String clipId, Duration at, {required String newClipId}) {
    final (track, clip) = _requireClip(clipId);
    _requireUnlocked(track, 'split clip');
    if (clipById(newClipId) != null) {
      throw ArgumentError('Clip id "$newClipId" already exists');
    }
    final (left, right) = clip.splitAt(at - clip.start, newClipId: newClipId);
    final remapped = [
      for (final t in transitions)
        if (t.fromClipId == clipId) t.copyWith(fromClipId: newClipId) else t,
    ];
    return _replaceTrack(
      track.copyWith(
        clips: [
          for (final c in track.clips)
            if (c.id == clipId) ...[left, right] else c,
        ],
      ),
      transitions: remapped,
    );
  }

  /// Trims a clip's head by [delta] (see [Clip.trimStart]).
  /// Throws if the result would overlap the previous clip.
  ///
  /// With [ripple] the clip keeps its timeline start (only its
  /// source window and length change) and every later clip on the
  /// track shifts by `-delta`, so adjacency after the clip is
  /// preserved instead of a gap opening/closing. Markers follow
  /// the content: markers at/after the clip start shift by
  /// `-delta`, and markers in the trimmed-away head are deleted.
  /// Other tracks do not move.
  Timeline trimClipStart(String clipId, Duration delta, {bool ripple = false}) {
    final (track, clip) = _requireClip(clipId);
    _requireUnlocked(track, 'trim clip');
    final trimmed = clip.trimStart(delta);
    if (!ripple) {
      _requireNoOverlap(track, trimmed);
      return _replaceClip(track, trimmed);
    }
    final anchored = trimmed.copyWith(start: clip.start);
    return _replaceTrack(
      track.copyWith(
        clips: [
          for (final c in track.clips)
            if (c.id == clipId)
              anchored
            else if (c.start >= clip.end)
              c.copyWith(start: c.start - delta)
            else
              c,
        ],
      ),
      markers: _rippleMarkers(
        boundary: clip.start,
        shift: -delta,
        removeFrom: delta > Duration.zero ? clip.start : null,
        removeTo: delta > Duration.zero ? clip.start + delta : null,
      ),
    );
  }

  /// Trims a clip's tail by [delta] (see [Clip.trimEnd]).
  /// Throws if the result would overlap the next clip.
  ///
  /// With [ripple] every later clip on the track shifts by [delta]
  /// so adjacency after the clip is preserved, and markers
  /// at/after the clip end shift by [delta] with them; markers in
  /// a trimmed-away tail are deleted.
  Timeline trimClipEnd(String clipId, Duration delta, {bool ripple = false}) {
    final (track, clip) = _requireClip(clipId);
    _requireUnlocked(track, 'trim clip');
    final trimmed = clip.trimEnd(delta);
    if (!ripple) {
      _requireNoOverlap(track, trimmed);
      return _replaceClip(track, trimmed);
    }
    return _replaceTrack(
      track.copyWith(
        clips: [
          for (final c in track.clips)
            if (c.id == clipId)
              trimmed
            else if (c.start >= clip.end)
              c.copyWith(start: c.start + delta)
            else
              c,
        ],
      ),
      markers: _rippleMarkers(
        boundary: clip.end,
        shift: delta,
        removeFrom: delta < Duration.zero ? clip.end + delta : null,
        removeTo: delta < Duration.zero ? clip.end : null,
      ),
    );
  }

  /// Moves a clip to [newStart], optionally onto another track of the
  /// same type ([toTrackId]). Throws on overlap or locked tracks.
  /// Transitions that stop being between adjacent clips are pruned.
  Timeline moveClip(String clipId, Duration newStart, {String? toTrackId}) {
    final (track, clip) = _requireClip(clipId);
    _requireUnlocked(track, 'move clip');
    if (newStart.isNegative) {
      throw ArgumentError.value(newStart, 'newStart', 'Must be >= 0');
    }
    final target = toTrackId == null ? track : _requireTrack(toTrackId);
    if (target.type != track.type) {
      throw ArgumentError(
        'Cannot move a ${track.type.name} clip onto a '
        '${target.type.name} track',
      );
    }
    _requireUnlocked(target, 'move clip');
    final moved = clip.copyWith(start: newStart);
    if (target.overlaps(moved, ignoreClipId: clipId)) {
      throw ArgumentError(
        'Moving clip "$clipId" to $newStart overlaps another clip '
        'on track "${target.id}"',
      );
    }
    if (target.id == track.id) {
      return _replaceClip(track, moved);
    }
    final withoutSource = track.copyWith(
      clips: [
        for (final c in track.clips)
          if (c.id != clipId) c,
      ],
    );
    final withTarget = target.copyWith(clips: [...target.clips, moved]);
    return _rebuild(
      tracks: [
        for (final t in tracks)
          if (t.id == track.id)
            withoutSource
          else if (t.id == target.id)
            withTarget
          else
            t,
      ],
    );
  }

  /// Reorders a clip within its track to position [newIndex], then
  /// re-packs the track's clips back-to-back starting from the first
  /// clip's original start (durations preserved, gaps removed).
  /// Transitions that stop being adjacent are pruned.
  Timeline reorderClip(String trackId, String clipId, int newIndex) {
    final track = _requireTrack(trackId);
    _requireUnlocked(track, 'reorder clip');
    final clips = [...track.clips];
    final oldIndex = clips.indexWhere((c) => c.id == clipId);
    if (oldIndex < 0) {
      throw ArgumentError('Clip "$clipId" is not on track "$trackId"');
    }
    if (newIndex < 0 || newIndex >= clips.length) {
      throw RangeError.range(newIndex, 0, clips.length - 1, 'newIndex');
    }
    final moved = clips.removeAt(oldIndex);
    clips.insert(newIndex, moved);
    var cursor = track.clips.first.start;
    final repacked = <Clip>[];
    for (final clip in clips) {
      repacked.add(clip.copyWith(start: cursor));
      cursor += clip.duration;
    }
    return _replaceTrack(track.copyWith(clips: repacked));
  }

  /// Duplicates a clip. By default the copy goes immediately after the
  /// original; pass [atStart] to place it elsewhere on the same track.
  /// Throws if the destination overlaps an existing clip.
  ///
  /// With [ripple] (the editor's Duplicate action) the copy is
  /// inserted immediately after the original and every later clip
  /// on the track shifts right by the copy's duration, so a packed
  /// track duplicates without overlap; markers at/after the
  /// original's end shift right with those clips (markers inside
  /// the original stay; the copy gets no markers of its own).
  /// [ripple] and [atStart] are mutually exclusive.
  Timeline duplicateClip(
    String clipId,
    String newClipId, {
    Duration? atStart,
    bool ripple = false,
  }) {
    final (track, clip) = _requireClip(clipId);
    _requireUnlocked(track, 'duplicate clip');
    if (clipById(newClipId) != null) {
      throw ArgumentError('Clip id "$newClipId" already exists');
    }
    if (ripple && atStart != null) {
      throw ArgumentError('duplicateClip: ripple and atStart conflict');
    }
    final copy = clip.duplicate(newClipId, atStart: atStart);
    if (!ripple) {
      if (track.overlaps(copy)) {
        throw ArgumentError(
          'Duplicating clip "$clipId" at ${copy.start} overlaps another '
          'clip on track "${track.id}"; pass atStart to place it elsewhere',
        );
      }
      return _replaceTrack(track.copyWith(clips: [...track.clips, copy]));
    }
    return _replaceTrack(
      track.copyWith(
        clips: [
          for (final c in track.clips)
            if (c.start >= clip.end)
              c.copyWith(start: c.start + clip.duration)
            else
              c,
          copy,
        ],
      ),
      markers: _rippleMarkers(boundary: clip.end, shift: clip.duration),
    );
  }

  /// Replaces a clip's media reference, keeping timing, speed,
  /// keyframes, properties (effects) and base values exactly.
  /// Optionally resets [sourceIn] / [label] for the new media.
  /// Whether the new media is long enough / the right kind is the
  /// caller's (media layer's) check — core has no probe data.
  Timeline replaceClipMedia(
    String clipId,
    String? newMediaId, {
    Duration? sourceIn,
    String? label,
  }) {
    final (track, clip) = _requireClip(clipId);
    _requireUnlocked(track, 'replace clip media');
    return _replaceClip(
      track,
      clip.copyWith(
        mediaId: newMediaId,
        sourceIn: sourceIn ?? clip.sourceIn,
        label: label ?? clip.label,
      ),
    );
  }

  /// Sets/clears reverse playback on a media clip. Reverse and
  /// freeze are mutually exclusive states: reversing a freeze frame
  /// is refused (unfreeze first) rather than silently dropping the
  /// freeze. Generated clips (no media) cannot reverse.
  Timeline setClipReversed(String clipId, bool reversed) {
    final (track, clip) = _requireClip(clipId);
    _requireUnlocked(track, 'reverse clip');
    if (clip.mediaId == null) {
      throw StateError('Clip "${clip.label}" has no media to reverse.');
    }
    if (reversed && clip.freezeFrame) {
      throw StateError(
        'Clip "${clip.label}" is a freeze frame; unfreeze it '
        'before reversing.',
      );
    }
    return _replaceClip(track, clip.copyWith(reversed: reversed));
  }

  /// Freezes a media clip on the source frame at [atSource]
  /// (default: its current [Clip.sourceIn]) for its whole timeline
  /// duration, or unfreezes it (playback resumes from the frozen
  /// instant). Freezing clears reverse — direction is meaningless
  /// for a held frame, and the held instant is what the user saw.
  Timeline setClipFreezeFrame(
    String clipId, {
    required bool freeze,
    Duration? atSource,
  }) {
    final (track, clip) = _requireClip(clipId);
    _requireUnlocked(track, 'freeze clip');
    if (clip.mediaId == null) {
      throw StateError('Clip "${clip.label}" has no media to freeze.');
    }
    if (!freeze) {
      return _replaceClip(track, clip.copyWith(freezeFrame: false));
    }
    final at = atSource ?? clip.sourceIn;
    if (at.isNegative) {
      throw ArgumentError.value(at, 'atSource', 'Must be >= 0');
    }
    return _replaceClip(
      track,
      clip.copyWith(freezeFrame: true, reversed: false, sourceIn: at),
    );
  }

  /// Sets a clip's playback speed (see [Clip.withSpeed]).
  /// Throws if the resized clip would overlap its neighbour.
  Timeline setClipSpeed(
    String clipId,
    double speed, {
    bool keepTimelineDuration = false,
  }) {
    final (track, clip) = _requireClip(clipId);
    _requireUnlocked(track, 'change clip speed');
    final resized = clip.withSpeed(
      speed,
      keepTimelineDuration: keepTimelineDuration,
    );
    _requireNoOverlap(track, resized);
    return _replaceClip(track, resized);
  }

  /// Sets a clip's base property value (position/scale/rotate/opacity/
  /// volume — the value used where no keyframe track overrides it).
  Timeline setClipBaseValue(
    String clipId,
    KeyframeProperty property,
    double value,
  ) {
    final (track, clip) = _requireClip(clipId);
    _requireUnlocked(track, 'edit clip');
    return _replaceClip(track, clip.withBaseValue(property, value));
  }

  /// Inserts/replaces a keyframe on a clip (clip-local time).
  Timeline upsertKeyframe(
    String clipId,
    KeyframeProperty property,
    Keyframe keyframe,
  ) {
    final (track, clip) = _requireClip(clipId);
    _requireUnlocked(track, 'edit keyframes');
    return _replaceClip(track, clip.upsertKeyframe(property, keyframe));
  }

  /// Removes the keyframe at clip-local [time] from a clip property.
  Timeline removeKeyframe(
    String clipId,
    KeyframeProperty property,
    Duration time,
  ) {
    final (track, clip) = _requireClip(clipId);
    _requireUnlocked(track, 'edit keyframes');
    return _replaceClip(track, clip.removeKeyframe(property, time));
  }

  // ---------------------------------------------------------------------
  // Transitions & markers
  // ---------------------------------------------------------------------

  /// Adds a transition between two clips that must be adjacent
  /// (`from.end == to.start`) on the same track. Duration must not
  /// exceed the shorter clip. One transition per cut.
  Timeline addTransition(Transition transition) {
    final from = locateClip(transition.fromClipId);
    final to = locateClip(transition.toClipId);
    if (from == null) {
      throw ArgumentError(
        'Transition source clip "${transition.fromClipId}" not found',
      );
    }
    if (to == null) {
      throw ArgumentError(
        'Transition target clip "${transition.toClipId}" not found',
      );
    }
    if (from.$1.id != to.$1.id) {
      throw ArgumentError('Transition clips must be on the same track');
    }
    _requireUnlocked(from.$1, 'add transition');
    if (from.$2.end != to.$2.start) {
      throw ArgumentError(
        'Transition clips must be adjacent '
        '(${from.$2.id} ends ${from.$2.end}, ${to.$2.id} starts '
        '${to.$2.start})',
      );
    }
    final shorter = from.$2.duration < to.$2.duration
        ? from.$2.duration
        : to.$2.duration;
    if (transition.duration > shorter) {
      throw ArgumentError(
        'Transition duration ${transition.duration} exceeds the shorter '
        'clip ($shorter)',
      );
    }
    if (transitions.any((t) => t.id == transition.id)) {
      throw ArgumentError('Transition id "${transition.id}" already exists');
    }
    if (transitions.any(
      (t) =>
          t.fromClipId == transition.fromClipId &&
          t.toClipId == transition.toClipId,
    )) {
      throw ArgumentError(
        'A transition already exists between ${transition.fromClipId} '
        'and ${transition.toClipId}',
      );
    }
    return _rebuild(
      tracks: tracks,
      transitions: [...transitions, transition],
      pruneTransitions: false,
    );
  }

  /// Removes a transition by id. Throws if it does not exist.
  Timeline removeTransition(String transitionId) {
    if (!transitions.any((t) => t.id == transitionId)) {
      throw ArgumentError('Transition "$transitionId" not found');
    }
    return _rebuild(
      tracks: tracks,
      transitions: [
        for (final t in transitions)
          if (t.id != transitionId) t,
      ],
      pruneTransitions: false,
    );
  }

  /// The transition at the cut after [clipId], if any.
  Transition? transitionAfter(String clipId) {
    for (final t in transitions) {
      if (t.fromClipId == clipId) return t;
    }
    return null;
  }

  /// Adds a marker. Throws on duplicate id.
  Timeline addMarker(TimelineMarker marker) {
    if (markers.any((m) => m.id == marker.id)) {
      throw ArgumentError('Marker id "${marker.id}" already exists');
    }
    return _rebuild(
      tracks: tracks,
      markers: [...markers, marker],
      pruneTransitions: false,
    );
  }

  /// Replaces a marker (rename / move / recolour) by id.
  /// Throws if it does not exist.
  Timeline updateMarker(TimelineMarker marker) {
    if (!markers.any((m) => m.id == marker.id)) {
      throw ArgumentError('Marker "${marker.id}" not found');
    }
    return _rebuild(
      tracks: tracks,
      markers: [
        for (final m in markers)
          if (m.id == marker.id) marker else m,
      ],
      pruneTransitions: false,
    );
  }

  /// First marker strictly after [time], or null (marker jump).
  TimelineMarker? nextMarker(Duration time) {
    for (final marker in markers) {
      if (marker.time > time) return marker;
    }
    return null;
  }

  /// Last marker strictly before [time], or null (marker jump).
  TimelineMarker? previousMarker(Duration time) {
    TimelineMarker? result;
    for (final marker in markers) {
      if (marker.time < time) result = marker;
    }
    return result;
  }

  /// Removes a marker by id. Throws if it does not exist.
  Timeline removeMarker(String markerId) {
    if (!markers.any((m) => m.id == markerId)) {
      throw ArgumentError('Marker "$markerId" not found');
    }
    return _rebuild(
      tracks: tracks,
      markers: [
        for (final m in markers)
          if (m.id != markerId) m,
      ],
      pruneTransitions: false,
    );
  }

  // ---------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------

  Track _requireTrack(String trackId) {
    final track = trackById(trackId);
    if (track == null) throw ArgumentError('Track "$trackId" not found');
    return track;
  }

  (Track, Clip) _requireClip(String clipId) {
    final located = locateClip(clipId);
    if (located == null) throw ArgumentError('Clip "$clipId" not found');
    return located;
  }

  void _requireUnlocked(Track track, String action) {
    if (track.locked) {
      throw StateError('Cannot $action: track "${track.id}" is locked');
    }
  }

  void _requireNoOverlap(Track track, Clip candidate) {
    if (track.overlaps(candidate, ignoreClipId: candidate.id)) {
      throw ArgumentError(
        'Clip "${candidate.id}" would overlap another clip on '
        'track "${track.id}"',
      );
    }
  }

  Timeline _replaceClip(Track track, Clip clip) {
    return _replaceTrack(
      track.copyWith(
        clips: [
          for (final c in track.clips)
            if (c.id == clip.id) clip else c,
        ],
      ),
    );
  }

  Timeline _replaceTrack(
    Track updated, {
    List<Transition>? transitions,
    List<TimelineMarker>? markers,
    bool pruneTransitions = true,
  }) {
    return _rebuild(
      tracks: [
        for (final t in tracks)
          if (t.id == updated.id) updated else t,
      ],
      transitions: transitions,
      markers: markers,
      pruneTransitions: pruneTransitions,
    );
  }

  /// Markers following a ripple edit (keyframe-depth slice):
  /// markers at/after [boundary] shift by [shift] with the clips
  /// they pointed at; markers inside a removed span
  /// ([removeFrom], [removeTo]) are deleted with the content they
  /// marked (undo restores them, like every timeline edit).
  /// Beat markers follow the same rule — they mark timeline
  /// content, so a ripple that moves the content moves them.
  List<TimelineMarker> _rippleMarkers({
    required Duration boundary,
    required Duration shift,
    Duration? removeFrom,
    Duration? removeTo,
  }) {
    final result = <TimelineMarker>[];
    for (final marker in markers) {
      if (removeFrom != null &&
          removeTo != null &&
          marker.time >= removeFrom &&
          marker.time < removeTo) {
        continue;
      }
      if (marker.time >= boundary) {
        final moved = marker.time + shift;
        result.add(
          marker.copyWith(time: moved.isNegative ? Duration.zero : moved),
        );
      } else {
        result.add(marker);
      }
    }
    return result;
  }

  /// Builds the next timeline, pruning transitions whose clips vanished
  /// or stopped being adjacent (unless [pruneTransitions] is false for
  /// edits that cannot affect adjacency).
  Timeline _rebuild({
    required List<Track> tracks,
    List<Transition>? transitions,
    List<TimelineMarker>? markers,
    bool pruneTransitions = true,
  }) {
    var nextTransitions = transitions ?? this.transitions;
    if (pruneTransitions) {
      final byId = <String, (String, Clip)>{
        for (final track in tracks)
          for (final clip in track.clips) clip.id: (track.id, clip),
      };
      nextTransitions = [
        for (final t in nextTransitions)
          if (_transitionStillValid(t, byId)) t,
      ];
    }
    return Timeline(
      tracks: tracks,
      transitions: nextTransitions,
      markers: markers ?? this.markers,
    );
  }

  bool _transitionStillValid(
    Transition transition,
    Map<String, (String, Clip)> clipsById,
  ) {
    final from = clipsById[transition.fromClipId];
    final to = clipsById[transition.toClipId];
    if (from == null || to == null) return false;
    if (from.$1 != to.$1) return false;
    if (from.$2.end != to.$2.start) return false;
    final shorter = from.$2.duration < to.$2.duration
        ? from.$2.duration
        : to.$2.duration;
    return transition.duration <= shorter;
  }

  /// Serializes to the `.tongcut` JSON shape (schema v1).
  Map<String, Object?> toJson() => {
    'tracks': [for (final track in tracks) track.toJson()],
    'transitions': [for (final t in transitions) t.toJson()],
    'markers': [for (final m in markers) m.toJson()],
  };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory Timeline.fromJson(Map<String, Object?> json) {
    return Timeline(
      tracks: [
        for (final raw in asList(json['tracks'] ?? const [], 'timeline.tracks'))
          Track.fromJson(asMap(raw, 'timeline.tracks[]')),
      ],
      transitions: [
        for (final raw in asList(
          json['transitions'] ?? const [],
          'timeline.transitions',
        ))
          Transition.fromJson(asMap(raw, 'timeline.transitions[]')),
      ],
      markers: [
        for (final raw in asList(
          json['markers'] ?? const [],
          'timeline.markers',
        ))
          TimelineMarker.fromJson(asMap(raw, 'timeline.markers[]')),
      ],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Timeline &&
      listEquals(other.tracks, tracks) &&
      listEquals(other.transitions, transitions) &&
      listEquals(other.markers, markers);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(tracks),
    Object.hashAll(transitions),
    Object.hashAll(markers),
  );

  @override
  String toString() =>
      'Timeline(${tracks.length} tracks, $clipCount clips, '
      '${duration.inMilliseconds}ms)';
}
