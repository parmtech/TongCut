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

import 'dart:math' as math;

import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_motion/tongcut_motion.dart' as motion;
import 'package:tongcut_render/tongcut_render.dart';

import 'layer_animation.dart';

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

/// Tracks for [clip] with its layer animation (in/out/combo,
/// layer_animation.dart) merged over the user keyframes:
/// offsets/rotation add, scale/opacity multiply. The combined
/// curve is sampled (30–60 Hz, capped) into linear keyframe
/// tracks, so the shader/CPU preview and the FFmpeg export
/// expressions encode the identical sampled curve — preview =
/// export by construction, exactly like user keyframes.
/// Unreadable animation data throws (export refuses); callers
/// on fail-soft paths catch.
motion.TransformKeyframeTracks mergedMotionTracksForClip(core.Clip clip) {
  final set = layerAnimationForClip(clip);
  final user = motionTracksForClip(clip);
  if (!set.isActive) return user;
  final total = clip.duration.inMicroseconds / 1e6;
  final windows = layerAnimWindows(set, clip.duration);
  // Sample only where the curve moves: the in/out windows
  // (16 subdivisions each) plus a combo grid. FFmpeg's
  // expression parser rejects deeply nested if() chains
  // (~90 levels measured), so sampled tracks stay well under
  // that; collinear points are pruned per track below.
  final times = <double>{0, total};
  if (windows.inSec > 0) {
    for (var i = 0; i <= 16; i++) {
      times.add(windows.inSec * i / 16);
    }
  }
  if (windows.outSec > 0) {
    for (var i = 0; i <= 16; i++) {
      times.add(total - windows.outSec + windows.outSec * i / 16);
    }
  }
  if (set.combo != LayerAnimCombo.none) {
    final period = switch (set.combo) {
      LayerAnimCombo.pulse => 1.0,
      LayerAnimCombo.float => 2.4,
      LayerAnimCombo.sway => 2.0,
      LayerAnimCombo.spin => 4.0,
      LayerAnimCombo.shake => 0.09,
      LayerAnimCombo.bounce => 0.8,
      LayerAnimCombo.drift => 6.0,
      LayerAnimCombo.flicker => 0.5,
      LayerAnimCombo.heartbeat => 1.2,
      LayerAnimCombo.none => 1.0,
    };
    final step = math.max(period / 12, total / 40);
    for (var t = step; t < total; t += step) {
      times.add(t);
    }
  }
  for (final track in clip.keyframeTracks.values) {
    for (final kf in track.keyframes) {
      times.add(kf.time.inMicroseconds / 1e6);
    }
  }
  final rawSorted = times.where((t) => t >= 0 && t <= total).toList()..sort();
  final sorted = <double>[];
  for (final t in rawSorted) {
    if (sorted.isEmpty || t - sorted.last > 1e-6) sorted.add(t);
  }
  final base = motionBaseForClip(clip);
  double userValue(motion.KeyframeTrack? track, double fallback, double t) =>
      track == null || track.keyframes.isEmpty ? fallback : track.evaluate(t);
  final samples = [
    for (final t in sorted)
      (
        t,
        evaluateLayerAnimation(
          set,
          clip.duration,
          Duration(microseconds: (t * 1e6).round()),
        ),
      ),
  ];
  motion.KeyframeTrack? build(
    motion.KeyframeTrack? userTrack,
    double baseValue,
    double Function(LayerAnimTransform) component,
    double Function(double user, double anim) combine,
  ) {
    final values = [
      for (final (t, anim) in samples)
        combine(userValue(userTrack, baseValue, t), component(anim)),
    ];
    final animated =
        (userTrack != null && userTrack.keyframes.length > 1) ||
        values.any((v) => (v - values.first).abs() > 1e-9);
    if (!animated) return userTrack;
    // Prune points the linear interpolation between their
    // kept neighbours already reproduces (constant tails,
    // linear spin/drift), keeping expressions shallow.
    final kept = <int>[0];
    for (var i = 1; i < sorted.length - 1; i++) {
      final a = kept.last;
      final span = sorted[i + 1] - sorted[a];
      final lerp = span <= 0
          ? values[a]
          : values[a] +
                (values[i + 1] - values[a]) * (sorted[i] - sorted[a]) / span;
      if ((values[i] - lerp).abs() > 1e-4) kept.add(i);
    }
    if (sorted.length > 1) kept.add(sorted.length - 1);
    return motion.KeyframeTrack([
      for (final i in kept)
        motion.Keyframe(
          sorted[i],
          values[i],
          interpolation: motion.KeyframeInterpolation.linear,
        ),
    ]);
  }

  return motion.TransformKeyframeTracks(
    offsetX: build(user.offsetX, base.offsetX, (a) => a.dx, (u, a) => u + a),
    offsetY: build(user.offsetY, base.offsetY, (a) => a.dy, (u, a) => u + a),
    scale: build(
      user.scale,
      base.scale,
      (a) => a.scale,
      (u, a) => math.max(0.01, u * a),
    ),
    rotationDegrees: build(
      user.rotationDegrees,
      base.rotationDegrees,
      (a) => a.rotationDeg,
      (u, a) => u + a,
    ),
    opacity: build(
      user.opacity,
      base.opacity,
      (a) => a.opacity,
      (u, a) => (u * a).clamp(0.0, 1.0).toDouble(),
    ),
    blurSigma: user.blurSigma,
  );
}

/// Render-graph motion node for [clip] (user keyframes merged
/// with layer animation), or null when the combined transform
/// is identity. Throws on unreadable layer animation data.
MotionTransformNode? motionNodeForClip(core.Clip clip) {
  final node = MotionTransformNode(
    base: motionBaseForClip(clip),
    tracks: mergedMotionTracksForClip(clip),
  );
  return node.isIdentity ? null : node;
}

/// Resolved layer state of [clip] at clip-local [local] time —
/// what the preview stage shows and export expressions encode.
/// The keyframe editor passes [includeLayerAnimation] false so
/// its sliders/graph show the user keyframes alone (adding a
/// keyframe must not bake the preset animation in).
motion.TransformState motionStateAt(
  core.Clip clip,
  Duration local, {
  bool includeLayerAnimation = true,
}) => MotionTransformNode(
  base: motionBaseForClip(clip),
  tracks: includeLayerAnimation
      ? mergedMotionTracksForClip(clip)
      : motionTracksForClip(clip),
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

/// Log-scale speed slider mapping for the full blueprint range
/// 0.1x-100x: slider value -1..2 maps to 10^v, so 0.1/1/10/100x
/// are evenly spaced and slow speeds keep fine control.
double speedFromLogSlider(double value) =>
    math.pow(10, value.clamp(-1.0, 2.0)).toDouble();

/// Inverse of [speedFromLogSlider].
double logSliderFromSpeed(double speed) =>
    (math.log(speed.clamp(0.1, 100.0)) / math.ln10).clamp(-1.0, 2.0);

/// `atempo` only accepts 0.5..100 per instance; chain for slower
/// (0.1x = atempo=0.5,atempo=0.2). Shared by export and preview
/// audio so both retime identically.
String atempoChain(double speed) {
  final parts = <String>[];
  var remaining = speed;
  while (remaining < 0.5) {
    parts.add('atempo=0.5');
    remaining /= 0.5;
  }
  while (remaining > 100) {
    parts.add('atempo=100');
    remaining /= 100;
  }
  parts.add('atempo=${formatFilterNumber(remaining)}');
  return parts.join(',');
}

/// One slice of segmented variable-speed audio: timeline
/// [timelineStart]..[timelineEnd] (clip-local seconds) plays
/// source-offset [sourceStart]..[sourceEnd] at constant tempo.
typedef SpeedAudioSlice = ({
  double timelineStart,
  double timelineEnd,
  double sourceStart,
  double sourceEnd,
});

/// Slices partitioning clip-local [localStart]..[localEnd] for
/// segmented variable-speed audio. Boundaries sit on the curve's
/// control points (converted to timeline time) and subdivide so
/// no slice exceeds 0.5s of timeline (cap 64 slices), so audio
/// sync is exact at every slice boundary and the constant tempo
/// inside a slice tracks the curve closely.
List<SpeedAudioSlice> speedAudioSlices(
  StoredSpeedCurve stored, {
  Duration localStart = Duration.zero,
  Duration? localEnd,
}) {
  final spanSec = stored.sourceSpan.inMicroseconds / 1e6;
  final totalTimeline = stored.curve.timelineDuration(spanSec);
  final start = localStart.inMicroseconds / 1e6;
  final end = localEnd == null
      ? totalTimeline
      : math.min(localEnd.inMicroseconds / 1e6, totalTimeline);
  if (end <= start) return const [];
  final bounds = <double>{start, end};
  for (final point in stored.curve.points) {
    final t = stored.curve.sourceToTimeline(point.position * spanSec, spanSec);
    if (t > start && t < end) bounds.add(t);
  }
  final sorted = bounds.toList()..sort();
  final refined = <double>[];
  for (var i = 0; i < sorted.length - 1; i++) {
    final a = sorted[i];
    final b = sorted[i + 1];
    final parts = math.max(1, ((b - a) / 0.5).ceil());
    for (var j = 0; j < parts; j++) {
      refined.add(a + (b - a) * j / parts);
    }
  }
  refined.add(end);
  // Cap the slice count for very long clips (longer slices,
  // still exact at their boundaries).
  var times = refined;
  while (times.length - 1 > 64) {
    times = [
      for (var i = 0; i < times.length; i += 2) times[i],
      if (times.length.isEven) times.last,
    ];
  }
  double sourceAt(double t) => stored.curve.timelineToSource(t, spanSec);
  return [
    for (var i = 0; i < times.length - 1; i++)
      (
        timelineStart: times[i],
        timelineEnd: times[i + 1],
        sourceStart: sourceAt(times[i]),
        sourceEnd: sourceAt(times[i + 1]),
      ),
  ];
}

/// Filtergraph chains retiming the audio at [inputLabel] through
/// a variable speed curve in segments (see [speedAudioSlices]):
/// split, trim each source slice, `atempo` at the slice's exact
/// average speed (pitch preserved), pad/trim to the slice's
/// exact timeline duration (`atempo` output length is inexact
/// on short slices, which would drift sync), concat in order.
/// The input
/// must already be trimmed to the source-offset span
/// F(localStart)..F(localEnd) with timestamps reset to 0 — for a
/// reversed clip that is the chunk-reversed stream trimmed to
/// the same offsets, so the curve runs in playback order.
/// Output timestamps reset to 0 at [outputLabel].
List<String> variableSpeedAudioChains({
  required StoredSpeedCurve stored,
  required String inputLabel,
  required String outputLabel,
  required String scratchPrefix,
  Duration localStart = Duration.zero,
  Duration? localEnd,
}) {
  final slices = speedAudioSlices(
    stored,
    localStart: localStart,
    localEnd: localEnd,
  );
  if (slices.isEmpty) {
    return ['[$inputLabel]anull[$outputLabel]'];
  }
  final base = slices.first.sourceStart;
  String n(double v) => formatFilterNumber(v);
  if (slices.length == 1) {
    final s = slices.first;
    final tempo =
        (s.sourceEnd - s.sourceStart) / (s.timelineEnd - s.timelineStart);
    return [
      '[$inputLabel]${atempoChain(tempo)},apad,'
          'atrim=0:${n(s.timelineEnd - s.timelineStart)},'
          'asetpts=PTS-STARTPTS[$outputLabel]',
    ];
  }
  final chains = <String>[
    '[$inputLabel]asplit=${slices.length}'
        '${[for (var i = 0; i < slices.length; i++) '[${scratchPrefix}in$i]'].join()}',
  ];
  for (var i = 0; i < slices.length; i++) {
    final s = slices[i];
    final tempo =
        (s.sourceEnd - s.sourceStart) / (s.timelineEnd - s.timelineStart);
    chains.add(
      '[${scratchPrefix}in$i]'
      'atrim=start=${n(s.sourceStart - base)}:end=${n(s.sourceEnd - base)},'
      'asetpts=PTS-STARTPTS,${atempoChain(tempo)},apad,'
      'atrim=0:${n(s.timelineEnd - s.timelineStart)},asetpts=PTS-STARTPTS'
      '[${scratchPrefix}out$i]',
    );
  }
  chains.add(
    '${[for (var i = 0; i < slices.length; i++) '[${scratchPrefix}out$i]'].join()}'
    'concat=n=${slices.length}:v=0:a=1,asetpts=PTS-STARTPTS'
    '[$outputLabel]',
  );
  return chains;
}

/// True when [clip] carries any effect-parameter keyframe track.
bool hasEffectKeyframes(core.Clip clip) => core.effectKeyframeProperties.any(
  (p) => clip.keyframeTracks[p]?.isNotEmpty ?? false,
);

/// Effect-parameter value of [clip] at clip-local [local]: the
/// keyframe track when present, else [staticFallback] (the
/// static blurSigma/denoise property or grade slider).
double effectValueAt(
  core.Clip clip,
  core.KeyframeProperty property,
  Duration local,
  double staticFallback,
) {
  final track = clip.keyframeTracks[property];
  if (track == null || track.isEmpty) return staticFallback;
  return track.valueAt(local, fallback: staticFallback);
}

/// Builds the render-graph effect-keyframes node for [clip] from
/// its effect tracks plus the static fallbacks the caller read
/// (blurSigma/denoise properties, grade adjustment sliders), or
/// null when the clip has no effect tracks. When a node is
/// built the caller must strip the static blur/denoise/grade-
/// basic values from the other nodes — this node carries the
/// whole effect stack so effect opacity fades all of it.
EffectKeyframesNode? effectKeyframesNodeForClip(
  core.Clip clip, {
  required double staticBlur,
  required double staticDenoise,
  required double staticBrightness,
  required double staticContrast,
  required double staticSaturation,
}) {
  if (!hasEffectKeyframes(clip)) return null;
  return EffectKeyframesNode(
    blurTrack: _motionTrack(clip, core.KeyframeProperty.blur),
    denoiseTrack: _motionTrack(clip, core.KeyframeProperty.denoise),
    brightnessTrack: _motionTrack(clip, core.KeyframeProperty.brightness),
    contrastTrack: _motionTrack(clip, core.KeyframeProperty.contrast),
    saturationTrack: _motionTrack(clip, core.KeyframeProperty.saturation),
    effectOpacityTrack: _motionTrack(clip, core.KeyframeProperty.effectOpacity),
    staticBlur: staticBlur,
    staticDenoise: staticDenoise,
    staticBrightness: staticBrightness,
    staticContrast: staticContrast,
    staticSaturation: staticSaturation,
    staticEffectOpacity:
        clip.baseValues[core.KeyframeProperty.effectOpacity] ?? 1,
  );
}

/// Short detail label for preview layers, e.g.
/// `fxkf:blur+brightness+effectOpacity`, empty when none.
String describeEffectKeyframes(core.Clip clip) {
  final names = [
    for (final p in core.effectKeyframeProperties)
      if (clip.keyframeTracks[p]?.isNotEmpty ?? false) p.name,
  ];
  return names.isEmpty ? '' : 'fxkf:${names.join('+')}';
}
