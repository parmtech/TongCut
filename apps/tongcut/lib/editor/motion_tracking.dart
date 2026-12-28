/// Motion tracking + layer attach wiring (blueprint 5.5).
///
/// The tracker is the classic-CV NCC template matcher in
/// `tongcut_track` (no AI): the editor samples luma frames from the
/// source clip through the media gateway, tracks a user-seeded point
/// or object rectangle, and stores the resulting [trk.MotionTrack]
/// on the layer clip (overlay / text / sticker) as the JSON-safe
/// [motionAttachProperty], one undoable write. Sample times are
/// timeline-absolute, so preview evaluates the identical track at
/// the playhead and export compiles the identical samples into
/// piecewise-linear FFmpeg expressions (overlay x/y + scale +
/// rotation, drawtext x/y + fontsize, shape-sticker overlay x/y +
/// scale/rotation) — preview = export from one stored state.
///
/// Honest limits: NCC translation search does not estimate rotation
/// (samples carry rotation 0; follow-rotation only matters for
/// tracks with rotation, e.g. manual corrections / point pairs),
/// drawtext cannot rotate (export refuses follow-rotation text
/// attach with rotation instead of dropping it), and low-confidence
/// spans are surfaced for manual correction, never hidden.
library;

import 'dart:math' as math;

import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_track/tongcut_track.dart' as trk;

/// Clip property holding the [MotionAttach] JSON.
const String motionAttachProperty = 'motionAttach';

/// How the seed was tracked.
enum MotionTrackMode { point, object }

/// One layer's attachment to a motion track.
class MotionAttach {
  const MotionAttach({
    required this.track,
    required this.mode,
    this.sourceClipId,
    this.offsetX = 0,
    this.offsetY = 0,
    this.followScale = true,
    this.followRotation = false,
  });

  /// Tracked poses, timeline-absolute sample times.
  final trk.MotionTrack track;
  final MotionTrackMode mode;

  /// Base clip the track was sampled from (informational; the
  /// stored samples are the truth, so trimming the source does not
  /// silently re-track).
  final String? sourceClipId;

  /// Normalised offset from tracked point to layer centre.
  final double offsetX;
  final double offsetY;
  final bool followScale;
  final bool followRotation;

  trk.AttachSettings get settings => trk.AttachSettings(
    offset: trk.Vec2(offsetX, offsetY),
    followScale: followScale,
    followRotation: followRotation,
  );

  /// Layer centre (normalised), scale and rotation at [time] — the
  /// exact evaluation preview paints and export expressions encode.
  ({
    double centreX,
    double centreY,
    double scale,
    double rotationRad,
    double confidence,
  })
  evaluateAt(Duration time) {
    final placement = trk.attachedLayerPlacement(
      track: track,
      time: time,
      frameWidth: 1,
      frameHeight: 1,
      settings: settings,
    );
    return (
      centreX: placement.centerPx.x,
      centreY: placement.centerPx.y,
      scale: placement.scale,
      rotationRad: placement.rotationRad,
      confidence: placement.trackConfidence,
    );
  }

  bool get hasRotation =>
      track.samples.any((s) => s.rotationRad != 0) ||
      track.corrections.any((c) => c.rotationOffsetRad != 0);

  MotionAttach copyWith({
    trk.MotionTrack? track,
    double? offsetX,
    double? offsetY,
    bool? followScale,
    bool? followRotation,
  }) => MotionAttach(
    track: track ?? this.track,
    mode: mode,
    sourceClipId: sourceClipId,
    offsetX: offsetX ?? this.offsetX,
    offsetY: offsetY ?? this.offsetY,
    followScale: followScale ?? this.followScale,
    followRotation: followRotation ?? this.followRotation,
  );

  Map<String, Object?> toJson() => {
    'mode': mode.name,
    'sourceClipId': sourceClipId,
    'offsetX': offsetX,
    'offsetY': offsetY,
    'followScale': followScale,
    'followRotation': followRotation,
    'track': track.toJson(),
  };

  static MotionAttach fromJson(Map<String, Object?> json) {
    double numField(String key, double fallback) {
      final value = json[key];
      if (value == null) return fallback;
      if (value is! num || !value.isFinite) {
        throw FormatException('motionAttach.$key must be a number');
      }
      return value.toDouble();
    }

    bool boolField(String key, bool fallback) {
      final value = json[key];
      if (value == null) return fallback;
      if (value is! bool) {
        throw FormatException('motionAttach.$key must be a bool');
      }
      return value;
    }

    final rawTrack = json['track'];
    if (rawTrack is! Map) {
      throw const FormatException('motionAttach.track must be an object');
    }
    final modeName = json['mode'];
    final mode = MotionTrackMode.values
        .where((m) => m.name == modeName)
        .firstOrNull;
    if (mode == null) {
      throw FormatException('motionAttach.mode unknown: $modeName');
    }
    final sourceClipId = json['sourceClipId'];
    if (sourceClipId != null && sourceClipId is! String) {
      throw const FormatException('motionAttach.sourceClipId must be a string');
    }
    try {
      return MotionAttach(
        track: trk.MotionTrack.fromJson(rawTrack.cast<String, Object?>()),
        mode: mode,
        sourceClipId: sourceClipId as String?,
        offsetX: numField('offsetX', 0).clamp(-1, 1).toDouble(),
        offsetY: numField('offsetY', 0).clamp(-1, 1).toDouble(),
        followScale: boolField('followScale', true),
        followRotation: boolField('followRotation', false),
      );
    } on Object catch (e) {
      throw FormatException('motionAttach track unreadable: $e');
    }
  }
}

/// Attach stored on [clip], null when absent. Throws
/// [FormatException] on unreadable data — export refuses with the
/// reason; preview/UI use [motionAttachForClipOrNull].
MotionAttach? motionAttachForClip(core.Clip? clip) {
  final raw = clip?.properties[motionAttachProperty];
  if (raw == null) return null;
  if (raw is! Map) {
    throw const FormatException('clip motionAttach property must be an object');
  }
  return MotionAttach.fromJson(raw.cast<String, Object?>());
}

MotionAttach? motionAttachForClipOrNull(core.Clip? clip) {
  try {
    return motionAttachForClip(clip);
  } on Object {
    return null;
  }
}

/// FFmpeg expressions for an attached layer, in export time `t`:
/// centre as canvas fractions, scale multiplier, rotation radians.
/// Knots are the stored samples mapped through [exportTimeOf]
/// (transition shift), decimated to a bounded knot count; the
/// piecewise-linear form is the same interpolation
/// [MotionAttach.evaluateAt] paints in preview (linear tracks).
({String centreX, String centreY, String scale, String rotationRad})
motionAttachExpressions(
  MotionAttach attach, {
  required Duration Function(Duration timelineTime) exportTimeOf,
}) {
  // Evaluate corrected poses at each sample time (corrections and
  // offset/follow settings baked into the knots).
  final times = <double>[];
  final xs = <double>[];
  final ys = <double>[];
  final scales = <double>[];
  final rotations = <double>[];
  for (final sample in attach.track.samples) {
    final evaluated = attach.evaluateAt(sample.time);
    times.add(exportTimeOf(sample.time).inMicroseconds / 1e6);
    xs.add(evaluated.centreX);
    ys.add(evaluated.centreY);
    scales.add(evaluated.scale);
    rotations.add(evaluated.rotationRad);
  }
  String expr(List<double> values) {
    var points = [
      for (var i = 0; i < times.length; i++) trk.TimeValue(times[i], values[i]),
    ];
    // Export-time mapping can collapse knots across a transition
    // cut; keep strictly increasing times for the expression.
    final deduped = <trk.TimeValue>[];
    for (final point in points) {
      if (deduped.isEmpty || point.timeSeconds > deduped.last.timeSeconds) {
        deduped.add(point);
      }
    }
    points = trk.decimateTimeValues(deduped, 240);
    return trk.piecewiseLinearExpr(points);
  }

  return (
    centreX: expr(xs),
    centreY: expr(ys),
    scale: expr(scales),
    rotationRad: expr(rotations),
  );
}

/// Sample plan for tracking [clip] (the layer's time range) against
/// a source clip: frame times on the timeline + the source-media
/// times to extract. Sampling is capped ([maxSamples]) and the
/// rate follows the project fps up to 15/s — denser sampling tracks
/// faster motion; the cap keeps long clips tractable and the UI
/// states the rate used.
({
  List<Duration> timelineTimes,
  List<Duration> sourceTimes,
  double samplesPerSecond,
})
trackingSamplePlan({
  required core.Clip layer,
  required core.Clip source,
  required int projectFps,
  int maxSamples = 300,
}) {
  final start = layer.start > source.start ? layer.start : source.start;
  final end = layer.end < source.end ? layer.end : source.end;
  if (end <= start) {
    throw StateError(
      'Layer "${layer.label}" does not overlap base clip '
      '"${source.label}" on the timeline; nothing to track against.',
    );
  }
  final durationSeconds = (end - start).inMicroseconds / 1e6;
  var rate = math.min(projectFps.toDouble(), 15.0);
  if (durationSeconds * rate > maxSamples) {
    rate = maxSamples / durationSeconds;
  }
  final count = math.max(2, (durationSeconds * rate).floor() + 1);
  final timelineTimes = <Duration>[];
  final sourceTimes = <Duration>[];
  for (var i = 0; i < count; i++) {
    // Last sample sits just before the range end: there is no frame
    // at the exact end instant to extract/track.
    final fraction = i / count;
    final t =
        start +
        Duration(
          microseconds: ((end - start).inMicroseconds * fraction).round(),
        );
    timelineTimes.add(t);
    // Source-media time: clip-local timeline offset retimed by the
    // source clip's speed (freeze/reverse refuse in the caller —
    // a held/reversed frame has no forward motion to follow).
    final local = t - source.start;
    sourceTimes.add(
      source.sourceIn +
          Duration(microseconds: (local.inMicroseconds * source.speed).round()),
    );
  }
  return (
    timelineTimes: timelineTimes,
    sourceTimes: sourceTimes,
    samplesPerSecond: rate,
  );
}
