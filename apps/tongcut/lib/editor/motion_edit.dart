/// Motion wiring helpers (N4b): bridges tongcut_core's clip model
/// (keyframe tracks / base values / timeline transitions, which
/// round-trip `.tongcut` and survive split/trim) and tongcut_motion
/// (keyframe evaluation, speed curves, transition presets + FFmpeg
/// xfade builder), and builds the render-graph motion node shared
/// by preview and export.
///
/// Storage conventions (JSON-safe, round-trip the project format):
/// - Keyframes: core `Clip.keyframeTracks` + `baseValues`
///   (positionX/positionY/scale/rotation/opacity). Core easings map
///   1:1 to motion polynomial interpolations, so motion evaluation,
///   the preview stage and the export expressions are the same
///   curve exactly.
/// - Speed curve: clip property [speedCurveProperty] =
///   `{curve: SpeedCurve.toJson(), sourceDurationUs: int,
///   presetId: String?}`. `clip.speed` always holds the curve's
///   average speed and `clip.duration` its timeline duration, so
///   every existing consumer (preview audio atempo, inspector)
///   stays consistent; the curve adds the within-clip variation.
/// - Transition: core `Timeline.transitions` entry whose params
///   carry [transitionParam] = `TransitionInstance.toJson()`.
library;

import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_motion/tongcut_motion.dart' as motion;
import 'package:tongcut_render/tongcut_render.dart';

/// Clip property holding the speed curve (see header).
const String speedCurveProperty = 'motionSpeedCurve';

/// Transition params key holding the motion transition instance.
const String transitionParam = 'motionTransition';

/// Properties the Edit sheet keyframes, in display order.
const List<core.KeyframeProperty> motionProperties = [
  core.KeyframeProperty.positionX,
  core.KeyframeProperty.positionY,
  core.KeyframeProperty.scale,
  core.KeyframeProperty.rotation,
  core.KeyframeProperty.opacity,
];

motion.KeyframeInterpolation motionInterpolationFor(core.Easing easing) =>
    switch (easing) {
      core.Easing.linear => motion.KeyframeInterpolation.linear,
      core.Easing.easeIn => motion.KeyframeInterpolation.easeIn,
      core.Easing.easeOut => motion.KeyframeInterpolation.easeOut,
      core.Easing.easeInOut => motion.KeyframeInterpolation.easeInOut,
      core.Easing.hold => motion.KeyframeInterpolation.hold,
    };

core.Easing coreEasingFor(motion.KeyframeInterpolation interpolation) =>
    switch (interpolation) {
      motion.KeyframeInterpolation.linear => core.Easing.linear,
      motion.KeyframeInterpolation.easeIn => core.Easing.easeIn,
      motion.KeyframeInterpolation.easeOut => core.Easing.easeOut,
      motion.KeyframeInterpolation.easeInOut => core.Easing.easeInOut,
      motion.KeyframeInterpolation.hold => core.Easing.hold,
      // Bezier tracks only arrive from hand-written files; the
      // editor's nearest polynomial is easeInOut.
      motion.KeyframeInterpolation.bezier => core.Easing.easeInOut,
    };

motion.KeyframeTrack? _motionTrack(core.Clip clip, core.KeyframeProperty p) {
  final track = clip.keyframeTracks[p];
  if (track == null || track.isEmpty) return null;
  return motion.KeyframeTrack([
    for (final key in track.keyframes)
      motion.Keyframe(
        key.time.inMicroseconds / 1e6,
        key.value,
        interpolation: motionInterpolationFor(key.easingToNext),
      ),
  ]);
}

/// The clip's keyframe tracks as tongcut_motion tracks.
motion.TransformKeyframeTracks motionTracksForClip(core.Clip clip) =>
    motion.TransformKeyframeTracks(
      offsetX: _motionTrack(clip, core.KeyframeProperty.positionX),
      offsetY: _motionTrack(clip, core.KeyframeProperty.positionY),
      scale: _motionTrack(clip, core.KeyframeProperty.scale),
      rotationDegrees: _motionTrack(clip, core.KeyframeProperty.rotation),
      opacity: _motionTrack(clip, core.KeyframeProperty.opacity),
    );

/// Static base state from the clip's base values.
motion.TransformState motionBaseForClip(core.Clip clip) =>
    motion.TransformState(
      offsetX: clip.baseValues[core.KeyframeProperty.positionX] ?? 0,
      offsetY: clip.baseValues[core.KeyframeProperty.positionY] ?? 0,
      scale: clip.baseValues[core.KeyframeProperty.scale] ?? 1,
      rotationDegrees: clip.baseValues[core.KeyframeProperty.rotation] ?? 0,
      opacity: clip.baseValues[core.KeyframeProperty.opacity] ?? 1,
    );

/// Render-graph motion node for [clip], or null when the clip has
/// no keyframes and an identity base transform.
MotionTransformNode? motionNodeForClip(core.Clip clip) {
  final node = MotionTransformNode(
    base: motionBaseForClip(clip),
    tracks: motionTracksForClip(clip),
  );
  return node.isIdentity ? null : node;
}

/// Resolved layer state of [clip] at clip-local [local] time —
/// what the preview stage shows and export expressions encode.
motion.TransformState motionStateAt(core.Clip clip, Duration local) =>
    MotionTransformNode(
      base: motionBaseForClip(clip),
      tracks: motionTracksForClip(clip),
    ).evaluateAt(local.inMicroseconds / 1e6);

/// A stored speed curve plus the source span it retimes.
class StoredSpeedCurve {
  const StoredSpeedCurve({
    required this.curve,
    required this.sourceSpan,
    this.presetId,
  });

  final motion.SpeedCurve curve;

  /// Source-media span the curve maps onto the timeline.
  final Duration sourceSpan;

  final String? presetId;

  bool get isConstant => curve.isConstant;
  double get constantSpeed => curve.points.first.speed;
}

/// Reads the clip's speed curve, or null when none is stored.
/// Throws [FormatException] on unreadable stored data — export
/// refuses rather than silently dropping the retime.
StoredSpeedCurve? speedCurveForClip(core.Clip clip) {
  final raw = clip.properties[speedCurveProperty];
  if (raw == null) return null;
  if (raw is! Map) {
    throw FormatException('$speedCurveProperty must be an object, got $raw');
  }
  final map = raw.map((k, v) => MapEntry(k.toString(), v));
  final rawCurve = map['curve'];
  if (rawCurve is! Map) {
    throw const FormatException('speed curve needs a curve object');
  }
  final curve = motion.SpeedCurve.fromJson(
    rawCurve.map((k, v) => MapEntry(k.toString(), v)),
  );
  final spanUs = map['sourceDurationUs'];
  if (spanUs is! num || spanUs <= 0) {
    throw const FormatException('speed curve needs sourceDurationUs > 0');
  }
  return StoredSpeedCurve(
    curve: curve,
    sourceSpan: Duration(microseconds: spanUs.round()),
    presetId: map['presetId'] is String ? map['presetId'] as String : null,
  );
}

/// Source span a new curve should retime: the stored span when a
/// curve is already applied, else the clip's consumed source.
Duration sourceSpanForClip(core.Clip clip) {
  final stored = speedCurveForClip(clip);
  if (stored != null) return stored.sourceSpan;
  return clip.freezeFrame ? clip.duration : clip.sourceDuration;
}

/// Returns [clip] retimed by [curve] over [sourceSpan]: timeline
/// duration from the curve integral, `speed` = average speed,
/// keyframe times scaled to the new duration (relative position
/// preserved), curve stored in properties. A constant 1x curve
/// clears the stored curve and restores the source span.
core.Clip applySpeedCurveToClip(
  core.Clip clip,
  motion.SpeedCurve curve,
  Duration sourceSpan, {
  String? presetId,
}) {
  final spanSeconds = sourceSpan.inMicroseconds / 1e6;
  final timelineSeconds = curve.timelineDuration(spanSeconds);
  final newDuration = Duration(microseconds: (timelineSeconds * 1e6).round());
  if (newDuration <= Duration.zero) {
    throw ArgumentError('speed curve shrinks clip duration to zero');
  }
  final ratio = clip.duration.inMicroseconds == 0
      ? 1.0
      : newDuration.inMicroseconds / clip.duration.inMicroseconds;
  final properties = {...clip.properties};
  if (curve.isConstant && curve.points.first.speed == 1) {
    properties.remove(speedCurveProperty);
  } else {
    properties[speedCurveProperty] = {
      'curve': curve.toJson(),
      'sourceDurationUs': sourceSpan.inMicroseconds,
      'presetId': ?presetId,
    };
  }
  return clip.copyWith(
    duration: newDuration,
    speed: curve.averageSpeed(spanSeconds),
    properties: properties,
    keyframeTracks: [
      for (final track in clip.keyframeTracks.values)
        if (track.isNotEmpty)
          core.KeyframeTrack(track.property, [
            for (final key in track.keyframes)
              core.Keyframe(
                time: Duration(
                  microseconds: (key.time.inMicroseconds * ratio).round(),
                ),
                value: key.value,
                easingToNext: key.easingToNext,
              ),
          ]),
    ],
  );
}

/// FFmpeg `setpts` filter retiming source PTS through [curve]:
/// piecewise-linear sampling (33 points) of the exact
/// source->timeline integral, so the encoded frame times match
/// `SpeedCurve.sourceToTimeline` to well under a frame at editor
/// speeds. Constant curves use the exact divide instead.
String speedCurveSetptsFilter(
  StoredSpeedCurve stored, {
  double startOffsetSeconds = 0,
}) {
  final curve = stored.curve;
  if (curve.isConstant) {
    final base =
        'setpts=(PTS-STARTPTS)/${formatFilterNumber(curve.points.first.speed)}';
    return startOffsetSeconds == 0
        ? base
        : '$base+${formatFilterNumber(startOffsetSeconds)}/TB';
  }
  final spanSeconds = stored.sourceSpan.inMicroseconds / 1e6;
  const steps = 32;
  String n(double v) => formatFilterNumber(v);
  // T = source seconds since clip start.
  const t = '((PTS-STARTPTS)*TB)';
  var expr = n(curve.timelineDuration(spanSeconds));
  for (var i = steps - 1; i >= 0; i--) {
    final s0 = spanSeconds * i / steps;
    final s1 = spanSeconds * (i + 1) / steps;
    final t0 = curve.sourceToTimeline(s0, spanSeconds);
    final t1 = curve.sourceToTimeline(s1, spanSeconds);
    final linear = '(${n(t0)}+(${n(t1 - t0)})*(($t-${n(s0)})/${n(s1 - s0)}))';
    expr = i == steps - 1 ? linear : 'if(lt($t,${n(s1)}),$linear,$expr)';
  }
  return "setpts='(($expr)+${n(startOffsetSeconds)})/TB'";
}

/// Motion transition instance stored on a core transition, or null
/// when the transition has no motion params (legacy placeholder).
/// Throws [FormatException] on unreadable params.
motion.TransitionInstance? transitionInstanceFor(core.Transition transition) {
  final raw = transition.params[transitionParam];
  if (raw == null) return null;
  if (raw is! Map) {
    throw FormatException('$transitionParam must be an object, got $raw');
  }
  return motion.TransitionInstance.fromJson(
    raw.map((k, v) => MapEntry(k.toString(), v)),
  );
}

/// Core transition kind mirroring a motion instance (the core enum
/// is coarser; the motion params carry the exact preset).
core.TransitionKind coreKindForMotion(motion.TransitionInstance instance) =>
    switch (instance.kind) {
      motion.TransitionKind.fade => switch (instance.fadeThrough) {
        motion.FadeThrough.black => core.TransitionKind.dipToBlack,
        motion.FadeThrough.white => core.TransitionKind.dipToWhite,
        motion.FadeThrough.none => core.TransitionKind.fade,
      },
      motion.TransitionKind.dissolve => core.TransitionKind.dissolve,
      motion.TransitionKind.slide => core.TransitionKind.slide,
      motion.TransitionKind.wipe => core.TransitionKind.wipe,
      motion.TransitionKind.zoom => core.TransitionKind.zoom,
      motion.TransitionKind.blur => core.TransitionKind.blur,
      motion.TransitionKind.spin => core.TransitionKind.dissolve,
    };

/// Transition presets offered in the Edit sheet: only those with a
/// direct FFmpeg xfade equivalent, so preview and export match.
/// Spin / zoom-out have no xfade name in tongcut_motion and are
/// not offered (labelled in the sheet) instead of exporting a
/// substitute the preview did not show.
List<motion.TransitionPreset> get offeredTransitionPresets => [
  for (final preset in motion.transitionPresets)
    if (preset.instantiate().hasDirectXfade) preset,
];

/// Placed instance for an own-pack transition preset: the pack's
/// exact FFmpeg `xfade` primitive rides in `xfadeOverride` (export
/// uses it verbatim), kind stays dissolve for the generic preview
/// blend, and easing normalises to linear because xfade progress
/// is linear — preview must not show a curve export cannot do.
motion.TransitionInstance packTransitionInstance(
  assets.TransitionPreset preset, {
  double? durationSeconds,
}) => motion.TransitionInstance(
  kind: motion.TransitionKind.dissolve,
  durationSeconds: durationSeconds ?? preset.defaultDurationSeconds,
  presetId: 'pack-${preset.id}',
  xfadeOverride: preset.xfade,
);
