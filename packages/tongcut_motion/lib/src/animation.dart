/// Animation in/out/combo presets: a preset evaluated over a clip's
/// timeline yields a [TransformState] (offset/scale/rotation/opacity/
/// blur) for the preview renderer at any instant.
library;

import 'bezier.dart';
import 'transform.dart';

/// When a preset plays.
enum AnimationPhase {
  /// At clip start, settling into identity.
  inAnimation,

  /// At clip end, leaving from identity.
  outAnimation,

  /// Across the whole clip (looping-style motion, drift, pulse…).
  combo,
}

/// One stop inside an [AnimationPreset]: [state] at normalised
/// [position] (`0`-`1`) of the animation window, with the easing of the
/// segment to the next stop.
class AnimationStop {
  const AnimationStop(
    this.position,
    this.state, {
    this.easingToNext = CubicBezierEasing.easeInOut,
  });

  final double position;
  final TransformState state;
  final CubicBezierEasing easingToNext;
}

/// Own animation preset. Stops must start at position 0 and end at 1;
/// in-presets end at identity, out-presets start at identity, combo
/// presets span the clip.
class AnimationPreset {
  AnimationPreset({
    required this.id,
    required this.name,
    required this.phase,
    required this.defaultDurationSeconds,
    required List<AnimationStop> stops,
    required this.description,
  }) : stops = List<AnimationStop>.unmodifiable(_validated(stops)) {
    if (!defaultDurationSeconds.isFinite || defaultDurationSeconds <= 0) {
      throw ArgumentError.value(
        defaultDurationSeconds,
        'defaultDurationSeconds',
        'must be finite and > 0',
      );
    }
  }

  final String id;
  final String name;
  final AnimationPhase phase;
  final double defaultDurationSeconds;
  final List<AnimationStop> stops;
  final String description;

  static List<AnimationStop> _validated(List<AnimationStop> stops) {
    if (stops.length < 2) {
      throw ArgumentError('animation preset needs at least two stops');
    }
    final sorted = List<AnimationStop>.of(stops)
      ..sort((a, b) => a.position.compareTo(b.position));
    if (sorted.first.position != 0 || sorted.last.position != 1) {
      throw ArgumentError('animation stops must span positions 0 to 1');
    }
    for (var i = 0; i < sorted.length; i++) {
      final stop = sorted[i];
      if (!stop.position.isFinite || stop.position < 0 || stop.position > 1) {
        throw ArgumentError.value(
          stop.position,
          'stop.position',
          'must be in [0, 1]',
        );
      }
      TransformState.checked(
        offsetX: stop.state.offsetX,
        offsetY: stop.state.offsetY,
        scale: stop.state.scale,
        rotationDegrees: stop.state.rotationDegrees,
        opacity: stop.state.opacity,
        blurSigma: stop.state.blurSigma,
      );
      if (i > 0 && stop.position == sorted[i - 1].position) {
        throw ArgumentError('duplicate animation stop ${stop.position}');
      }
    }
    return sorted;
  }

  /// State at normalised window progress [progress] (clamped).
  TransformState evaluateProgress(double progress) {
    if (!progress.isFinite) {
      throw ArgumentError.value(progress, 'progress', 'must be finite');
    }
    final x = progress.clamp(0.0, 1.0);
    if (x <= 0) return stops.first.state;
    if (x >= 1) return stops.last.state;
    for (var i = 0; i < stops.length - 1; i++) {
      final a = stops[i];
      final b = stops[i + 1];
      if (x >= a.position && x <= b.position) {
        final local = (x - a.position) / (b.position - a.position);
        return a.state.lerp(b.state, a.easingToNext.evaluate(local));
      }
    }
    return stops.last.state;
  }

  /// State at clip-local [timeSeconds] of a clip lasting
  /// [clipDurationSeconds].
  ///
  /// In/out windows use [durationSeconds] (default:
  /// [defaultDurationSeconds]), clamped to the clip length — an
  /// over-long animation on a short clip fills the clip instead of
  /// erroring, matching editor behaviour. Combo presets always span
  /// the whole clip and ignore [durationSeconds]. Before an out-window
  /// the layer is at the first stop (identity for out presets); after
  /// an in-window it rests at the last stop (identity for in presets).
  TransformState evaluate(
    double timeSeconds,
    double clipDurationSeconds, {
    double? durationSeconds,
  }) {
    if (!timeSeconds.isFinite) {
      throw ArgumentError.value(timeSeconds, 'timeSeconds', 'must be finite');
    }
    if (!clipDurationSeconds.isFinite || clipDurationSeconds <= 0) {
      throw ArgumentError.value(
        clipDurationSeconds,
        'clipDurationSeconds',
        'must be finite and > 0',
      );
    }
    final requested = durationSeconds ?? defaultDurationSeconds;
    if (!requested.isFinite || requested <= 0) {
      throw ArgumentError.value(
        requested,
        'durationSeconds',
        'must be finite and > 0',
      );
    }
    final t = timeSeconds.clamp(0.0, clipDurationSeconds);
    return switch (phase) {
      AnimationPhase.combo => evaluateProgress(t / clipDurationSeconds),
      AnimationPhase.inAnimation => evaluateProgress(
        t / (requested < clipDurationSeconds ? requested : clipDurationSeconds),
      ),
      AnimationPhase.outAnimation => () {
        final window = requested < clipDurationSeconds
            ? requested
            : clipDurationSeconds;
        final start = clipDurationSeconds - window;
        if (t <= start) return stops.first.state;
        return evaluateProgress((t - start) / window);
      }(),
    };
  }
}

/// Composes an in-preset and an out-preset playing on the same clip
/// (either may be null). Overlap composes via [TransformState.compose]:
/// offsets/rotation add, scale/opacity multiply.
TransformState evaluateInOut({
  AnimationPreset? inPreset,
  AnimationPreset? outPreset,
  double? inDurationSeconds,
  double? outDurationSeconds,
  required double timeSeconds,
  required double clipDurationSeconds,
}) {
  if (inPreset != null && inPreset.phase != AnimationPhase.inAnimation) {
    throw ArgumentError('inPreset ${inPreset.id} is not an in-animation');
  }
  if (outPreset != null && outPreset.phase != AnimationPhase.outAnimation) {
    throw ArgumentError('outPreset ${outPreset.id} is not an out-animation');
  }
  var state = TransformState.identity;
  if (inPreset != null) {
    state = state.compose(
      inPreset.evaluate(
        timeSeconds,
        clipDurationSeconds,
        durationSeconds: inDurationSeconds,
      ),
    );
  }
  if (outPreset != null) {
    state = state.compose(
      outPreset.evaluate(
        timeSeconds,
        clipDurationSeconds,
        durationSeconds: outDurationSeconds,
      ),
    );
  }
  return state;
}

TransformState _s({
  double x = 0,
  double y = 0,
  double scale = 1,
  double rotation = 0,
  double opacity = 1,
  double blur = 0,
}) => TransformState(
  offsetX: x,
  offsetY: y,
  scale: scale,
  rotationDegrees: rotation,
  opacity: opacity,
  blurSigma: blur,
);

/// TongCut's own animation presets. Generic motion vocabulary, original
/// parameters; no third-party preset names or assets.
final List<AnimationPreset> animationPresets = <AnimationPreset>[
  // ---- In ----
  AnimationPreset(
    id: 'fade-in',
    name: 'Fade In',
    phase: AnimationPhase.inAnimation,
    defaultDurationSeconds: 0.5,
    description: 'Opacity 0 to 1.',
    stops: <AnimationStop>[
      AnimationStop(0, _s(opacity: 0)),
      AnimationStop(1, _s()),
    ],
  ),
  AnimationPreset(
    id: 'slide-in-left',
    name: 'Slide In Left',
    phase: AnimationPhase.inAnimation,
    defaultDurationSeconds: 0.5,
    description: 'Enters from the left edge with a fade.',
    stops: <AnimationStop>[
      AnimationStop(0, _s(x: -1, opacity: 0)),
      AnimationStop(1, _s()),
    ],
  ),
  AnimationPreset(
    id: 'slide-in-right',
    name: 'Slide In Right',
    phase: AnimationPhase.inAnimation,
    defaultDurationSeconds: 0.5,
    description: 'Enters from the right edge with a fade.',
    stops: <AnimationStop>[
      AnimationStop(0, _s(x: 1, opacity: 0)),
      AnimationStop(1, _s()),
    ],
  ),
  AnimationPreset(
    id: 'slide-in-up',
    name: 'Slide In Up',
    phase: AnimationPhase.inAnimation,
    defaultDurationSeconds: 0.5,
    description: 'Rises from below with a fade.',
    stops: <AnimationStop>[
      AnimationStop(0, _s(y: 1, opacity: 0)),
      AnimationStop(1, _s()),
    ],
  ),
  AnimationPreset(
    id: 'slide-in-down',
    name: 'Slide In Down',
    phase: AnimationPhase.inAnimation,
    defaultDurationSeconds: 0.5,
    description: 'Drops from above with a fade.',
    stops: <AnimationStop>[
      AnimationStop(0, _s(y: -1, opacity: 0)),
      AnimationStop(1, _s()),
    ],
  ),
  AnimationPreset(
    id: 'zoom-in-anim',
    name: 'Zoom In',
    phase: AnimationPhase.inAnimation,
    defaultDurationSeconds: 0.6,
    description: 'Grows from 60% scale while fading in.',
    stops: <AnimationStop>[
      AnimationStop(0, _s(scale: 0.6, opacity: 0)),
      AnimationStop(1, _s()),
    ],
  ),
  AnimationPreset(
    id: 'spin-in',
    name: 'Spin In',
    phase: AnimationPhase.inAnimation,
    defaultDurationSeconds: 0.7,
    description: 'Rotates in from -90 degrees, scaling up.',
    stops: <AnimationStop>[
      AnimationStop(
        0,
        _s(scale: 0.5, rotation: -90, opacity: 0),
        easingToNext: CubicBezierEasing.easeOutCubic,
      ),
      AnimationStop(1, _s()),
    ],
  ),
  AnimationPreset(
    id: 'pop-in',
    name: 'Pop In',
    phase: AnimationPhase.inAnimation,
    defaultDurationSeconds: 0.45,
    description: 'Overshoots to 108% scale, then settles.',
    stops: <AnimationStop>[
      AnimationStop(
        0,
        _s(scale: 0.6, opacity: 0),
        easingToNext: CubicBezierEasing.easeOut,
      ),
      AnimationStop(
        0.7,
        _s(scale: 1.08),
        easingToNext: CubicBezierEasing.easeInOut,
      ),
      AnimationStop(1, _s()),
    ],
  ),
  AnimationPreset(
    id: 'bounce-in',
    name: 'Bounce In',
    phase: AnimationPhase.inAnimation,
    defaultDurationSeconds: 0.8,
    description: 'Drops in and bounces twice, shrinking bounces.',
    stops: <AnimationStop>[
      AnimationStop(
        0,
        _s(y: -0.6, opacity: 0),
        easingToNext: CubicBezierEasing.easeIn,
      ),
      AnimationStop(0.45, _s(), easingToNext: CubicBezierEasing.easeOut),
      AnimationStop(0.65, _s(y: -0.12), easingToNext: CubicBezierEasing.easeIn),
      AnimationStop(0.82, _s(), easingToNext: CubicBezierEasing.easeOut),
      AnimationStop(0.92, _s(y: -0.04), easingToNext: CubicBezierEasing.easeIn),
      AnimationStop(1, _s()),
    ],
  ),
  AnimationPreset(
    id: 'blur-in',
    name: 'Blur In',
    phase: AnimationPhase.inAnimation,
    defaultDurationSeconds: 0.6,
    description: 'Sharpens from heavy blur while fading in.',
    stops: <AnimationStop>[
      AnimationStop(0, _s(opacity: 0, blur: 24)),
      AnimationStop(1, _s()),
    ],
  ),
  // ---- Out ----
  AnimationPreset(
    id: 'fade-out',
    name: 'Fade Out',
    phase: AnimationPhase.outAnimation,
    defaultDurationSeconds: 0.5,
    description: 'Opacity 1 to 0.',
    stops: <AnimationStop>[
      AnimationStop(0, _s()),
      AnimationStop(1, _s(opacity: 0)),
    ],
  ),
  AnimationPreset(
    id: 'slide-out-left',
    name: 'Slide Out Left',
    phase: AnimationPhase.outAnimation,
    defaultDurationSeconds: 0.5,
    description: 'Exits to the left edge with a fade.',
    stops: <AnimationStop>[
      AnimationStop(0, _s()),
      AnimationStop(1, _s(x: -1, opacity: 0)),
    ],
  ),
  AnimationPreset(
    id: 'slide-out-right',
    name: 'Slide Out Right',
    phase: AnimationPhase.outAnimation,
    defaultDurationSeconds: 0.5,
    description: 'Exits to the right edge with a fade.',
    stops: <AnimationStop>[
      AnimationStop(0, _s()),
      AnimationStop(1, _s(x: 1, opacity: 0)),
    ],
  ),
  AnimationPreset(
    id: 'slide-out-up',
    name: 'Slide Out Up',
    phase: AnimationPhase.outAnimation,
    defaultDurationSeconds: 0.5,
    description: 'Exits upward with a fade.',
    stops: <AnimationStop>[
      AnimationStop(0, _s()),
      AnimationStop(1, _s(y: -1, opacity: 0)),
    ],
  ),
  AnimationPreset(
    id: 'slide-out-down',
    name: 'Slide Out Down',
    phase: AnimationPhase.outAnimation,
    defaultDurationSeconds: 0.5,
    description: 'Exits downward with a fade.',
    stops: <AnimationStop>[
      AnimationStop(0, _s()),
      AnimationStop(1, _s(y: 1, opacity: 0)),
    ],
  ),
  AnimationPreset(
    id: 'zoom-out-anim',
    name: 'Zoom Out',
    phase: AnimationPhase.outAnimation,
    defaultDurationSeconds: 0.6,
    description: 'Shrinks to 60% scale while fading out.',
    stops: <AnimationStop>[
      AnimationStop(0, _s()),
      AnimationStop(1, _s(scale: 0.6, opacity: 0)),
    ],
  ),
  AnimationPreset(
    id: 'spin-out',
    name: 'Spin Out',
    phase: AnimationPhase.outAnimation,
    defaultDurationSeconds: 0.7,
    description: 'Rotates away to 90 degrees, scaling down.',
    stops: <AnimationStop>[
      AnimationStop(0, _s(), easingToNext: CubicBezierEasing.easeInCubic),
      AnimationStop(1, _s(scale: 0.5, rotation: 90, opacity: 0)),
    ],
  ),
  AnimationPreset(
    id: 'blur-out',
    name: 'Blur Out',
    phase: AnimationPhase.outAnimation,
    defaultDurationSeconds: 0.6,
    description: 'Blurs away while fading out.',
    stops: <AnimationStop>[
      AnimationStop(0, _s()),
      AnimationStop(1, _s(opacity: 0, blur: 24)),
    ],
  ),
  // ---- Combo (whole clip) ----
  AnimationPreset(
    id: 'combo-fade-zoom',
    name: 'Fade Zoom Combo',
    phase: AnimationPhase.combo,
    defaultDurationSeconds: 2,
    description: 'Fades and zooms in, holds, fades and zooms out.',
    stops: <AnimationStop>[
      AnimationStop(0, _s(scale: 0.85, opacity: 0)),
      AnimationStop(0.2, _s()),
      AnimationStop(0.8, _s()),
      AnimationStop(1, _s(scale: 1.1, opacity: 0)),
    ],
  ),
  AnimationPreset(
    id: 'combo-pulse',
    name: 'Pulse Combo',
    phase: AnimationPhase.combo,
    defaultDurationSeconds: 2,
    description: 'Gentle scale pulse across the clip.',
    stops: <AnimationStop>[
      AnimationStop(0, _s()),
      AnimationStop(0.25, _s(scale: 1.06)),
      AnimationStop(0.5, _s()),
      AnimationStop(0.75, _s(scale: 1.06)),
      AnimationStop(1, _s()),
    ],
  ),
  AnimationPreset(
    id: 'combo-drift',
    name: 'Drift Combo',
    phase: AnimationPhase.combo,
    defaultDurationSeconds: 4,
    description: 'Slow pan with a slight push-in (photo motion).',
    stops: <AnimationStop>[
      AnimationStop(
        0,
        _s(x: -0.04, scale: 1.08),
        easingToNext: CubicBezierEasing.linear,
      ),
      AnimationStop(1, _s(x: 0.04, scale: 1.16)),
    ],
  ),
  AnimationPreset(
    id: 'combo-wiggle',
    name: 'Wiggle Combo',
    phase: AnimationPhase.combo,
    defaultDurationSeconds: 1.5,
    description: 'Small rotation wiggle, settling at the end.',
    stops: <AnimationStop>[
      AnimationStop(0, _s()),
      AnimationStop(0.2, _s(rotation: -2.5)),
      AnimationStop(0.4, _s(rotation: 2.5)),
      AnimationStop(0.6, _s(rotation: -1.5)),
      AnimationStop(0.8, _s(rotation: 1.5)),
      AnimationStop(1, _s()),
    ],
  ),
];

/// Looks up an animation preset by [id]; throws [ArgumentError] if unknown.
AnimationPreset animationPresetById(String id) {
  for (final preset in animationPresets) {
    if (preset.id == id) return preset;
  }
  throw ArgumentError.value(id, 'id', 'unknown animation preset');
}

/// Presets of one [phase], in library order.
List<AnimationPreset> animationPresetsForPhase(AnimationPhase phase) =>
    animationPresets.where((preset) => preset.phase == phase).toList();
