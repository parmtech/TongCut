/// Music auto-loop + beat-grid trim maths (share/loop slice).
///
/// Pure Dart, no platform dependency: given a music clip's loop
/// length, a timeline target end and (optionally) a BPM, this plans
/// the repeated clip segments that tile the timeline, and snaps a
/// duration onto the beat grid. The editor controller turns a plan
/// into real timeline clips in one undoable command, so preview
/// audio and export see exactly the same repeated clips — there is
/// no separate looping path in the renderers to drift.
///
/// Beat maths is grid maths from a known BPM (bundled own loops
/// record theirs; imported music can have one set by the user).
/// This is NOT beat detection: no audio is analysed, and nothing
/// here claims the music's first beat sits at the clip start —
/// the grid is anchored at the clip start, which is where the
/// bundled loops begin.
library;

/// BPM range accepted for beat-grid work. Outside it the grid is
/// almost certainly a typo, so callers refuse honestly.
const double minMusicBpm = 30;
const double maxMusicBpm = 300;

/// Hard cap on repeated segments one loop action may create, so a
/// 0.1 s loop on a 4-hour timeline cannot create 144k clips.
const int maxMusicLoopSegments = 512;

bool isUsableBpm(num? bpm) =>
    bpm != null && bpm.isFinite && bpm >= minMusicBpm && bpm <= maxMusicBpm;

/// Duration of one beat at [bpm]. Throws [ArgumentError] outside
/// [minMusicBpm]..[maxMusicBpm].
Duration beatDuration(num bpm) {
  if (!isUsableBpm(bpm)) {
    throw ArgumentError.value(
      bpm,
      'bpm',
      'Must be within $minMusicBpm..$maxMusicBpm',
    );
  }
  return Duration(microseconds: (Duration.microsecondsPerMinute / bpm).round());
}

/// Whole beats that fit in [duration] at [bpm] (floor).
int wholeBeatsIn(Duration duration, num bpm) {
  final beatUs = beatDuration(bpm).inMicroseconds;
  if (duration <= Duration.zero) return 0;
  return duration.inMicroseconds ~/ beatUs;
}

/// How [snapDurationToBeatGrid] rounds to the grid.
enum BeatSnap { floor, nearest, ceil }

/// Snaps [duration] onto the beat grid at [bpm]: the result is a
/// whole number of beats. [BeatSnap.floor] never exceeds the input
/// (used for loop ends, which must not pass the timeline end);
/// [BeatSnap.nearest] is the closest grid point, at least one beat
/// for a positive input (used for trimming one clip); ceil is the
/// first grid point at or past the input. Zero/negative input
/// snaps to zero.
Duration snapDurationToBeatGrid(
  Duration duration,
  num bpm, {
  BeatSnap mode = BeatSnap.nearest,
}) {
  final beat = beatDuration(bpm);
  if (duration <= Duration.zero) return Duration.zero;
  final exact = duration.inMicroseconds / beat.inMicroseconds;
  final beats = switch (mode) {
    BeatSnap.floor => exact.floor(),
    BeatSnap.nearest => exact.round(),
    BeatSnap.ceil => exact.ceil(),
  };
  final clamped = mode == BeatSnap.floor ? beats : (beats < 1 ? 1 : beats);
  return beat * clamped;
}

/// One repeated segment of a music loop plan: a clip starting at
/// [start] lasting [duration], reading the source from the same
/// offset as the original clip.
class MusicLoopSegment {
  const MusicLoopSegment({
    required this.index,
    required this.start,
    required this.duration,
  });

  /// 0 is the first (original) segment.
  final int index;
  final Duration start;
  final Duration duration;
  Duration get end => start + duration;

  @override
  String toString() => 'segment $index $start +$duration';
}

/// The result of [planMusicLoop].
class MusicLoopPlan {
  const MusicLoopPlan({
    required this.segments,
    required this.requestedEnd,
    required this.beatTrimApplied,
    required this.beats,
  });

  /// Segments tiling `[start, end)` back to back, no gaps/overlaps.
  final List<MusicLoopSegment> segments;

  /// The end the caller asked for (timeline end / next clip).
  final Duration requestedEnd;

  /// True when the end was snapped down onto the beat grid.
  final bool beatTrimApplied;

  /// Whole beats covered from the start, when a BPM was given.
  final int? beats;

  Duration get start => segments.first.start;
  Duration get end => segments.last.end;
  Duration get covered => end - start;
}

/// Plans repeated [segmentDuration] loops from [start] up to (never
/// past) [targetEnd]. The last segment is trimmed to land exactly
/// on the end. With [beatTrim] and a usable [bpm], the end first
/// snaps DOWN to a whole number of beats from [start] — unless
/// that would leave less than one beat, in which case the exact
/// end is kept and [MusicLoopPlan.beatTrimApplied] is false (the
/// caller says so honestly instead of deleting the music).
///
/// Throws [ArgumentError] for a non-positive segment, a target at
/// or before [start], an unusable BPM when beat-trimming, or a
/// plan needing more than [maxMusicLoopSegments] segments.
MusicLoopPlan planMusicLoop({
  required Duration start,
  required Duration segmentDuration,
  required Duration targetEnd,
  num? bpm,
  bool beatTrim = false,
}) {
  if (segmentDuration <= Duration.zero) {
    throw ArgumentError.value(
      segmentDuration,
      'segmentDuration',
      'Must be > 0',
    );
  }
  if (targetEnd <= start) {
    throw ArgumentError.value(
      targetEnd,
      'targetEnd',
      'Must be after start $start',
    );
  }
  var end = targetEnd;
  var applied = false;
  int? beats;
  if (bpm != null && isUsableBpm(bpm)) {
    beats = wholeBeatsIn(targetEnd - start, bpm);
  }
  if (beatTrim) {
    if (!isUsableBpm(bpm)) {
      throw ArgumentError.value(
        bpm,
        'bpm',
        'Beat trim needs a BPM within $minMusicBpm..$maxMusicBpm',
      );
    }
    final snapped =
        start +
        snapDurationToBeatGrid(targetEnd - start, bpm!, mode: BeatSnap.floor);
    if (snapped > start) {
      applied = snapped != targetEnd;
      end = snapped;
      beats = wholeBeatsIn(end - start, bpm);
    }
  }
  final totalUs = (end - start).inMicroseconds;
  final count =
      (totalUs + segmentDuration.inMicroseconds - 1) ~/
      segmentDuration.inMicroseconds;
  if (count > maxMusicLoopSegments) {
    throw ArgumentError(
      'Looping a ${_fmt(segmentDuration)} clip to ${_fmt(end)} would '
      'need $count clips (limit $maxMusicLoopSegments). Trim the '
      'timeline or use a longer loop.',
    );
  }
  final segments = <MusicLoopSegment>[];
  var cursor = start;
  var index = 0;
  while (cursor < end) {
    final remaining = end - cursor;
    final duration = remaining < segmentDuration ? remaining : segmentDuration;
    segments.add(
      MusicLoopSegment(index: index++, start: cursor, duration: duration),
    );
    cursor += duration;
  }
  return MusicLoopPlan(
    segments: List.unmodifiable(segments),
    requestedEnd: targetEnd,
    beatTrimApplied: applied,
    beats: beats,
  );
}

String _fmt(Duration d) => '${(d.inMicroseconds / 1e6).toStringAsFixed(1)}s';
