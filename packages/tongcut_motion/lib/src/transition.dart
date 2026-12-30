/// Transition library model: own presets (fade / dissolve / slide / wipe /
/// zoom / blur / spin) with parameters. Rendering is the GPU preview's
/// job; export mapping to FFmpeg xfade lives in ffmpeg_transition.dart.
library;

import 'bezier.dart';

/// Transition family.
enum TransitionKind { fade, dissolve, slide, wipe, zoom, blur, spin }

/// Direction a transition travels / grows / turns. Which values are valid
/// depends on the kind; [TransitionInstance] validates the combination.
enum TransitionDirection {
  none,
  left,
  right,
  up,
  down,
  inward,
  outward,
  clockwise,
  counterClockwise,
}

/// For [TransitionKind.fade]: crossfade directly, or dip through a colour.
enum FadeThrough { none, black, white }

/// Audio crossfade curve names accepted by FFmpeg `acrossfade`
/// (`c1`/`c2` options). Kept as an enum so a typo can never reach ffmpeg.
enum AudioFadeCurve {
  tri,
  qsin,
  esin,
  hsin,
  log,
  ipar,
  qua,
  cub,
  squ,
  cbr,
  par,
  exp,
  iqsin,
}

/// FFmpeg `xfade` primitive names a pack transition may name
/// directly via [TransitionInstance.xfadeOverride]. Generic FFmpeg
/// vocabulary only; the pack's own timing/easing choices ride on
/// top. Anything outside this set is refused, never passed through
/// to the filtergraph.
const Set<String> kXfadePrimitiveNames = {
  'fade',
  'fadeblack',
  'fadewhite',
  'dissolve',
  'wipeleft',
  'wiperight',
  'wipeup',
  'wipedown',
  'slideleft',
  'slideright',
  'slideup',
  'slidedown',
  'circleopen',
  'circleclose',
  'circlecrop',
  'pixelize',
  'radial',
  'smoothleft',
  'smoothright',
  'diagtl',
  'diagtr',
  'zoomin',
  'hblur',
  'squeezeh',
  'rectcrop',
  'distance',
  'smoothup',
  'smoothdown',
  'vertopen',
  'vertclose',
  'horzopen',
  'horzclose',
  'diagbl',
  'diagbr',
  'hlslice',
  'hrslice',
  'vuslice',
  'vdslice',
  'fadegrays',
  'squeezev',
};

/// One placed transition between two clips, with user-tuned parameters.
///
/// [softness] is edge feathering `[0, 1]` and [intensity] is effect
/// strength multiplier (`1.0` = preset default); both are honoured by the
/// GPU preview. FFmpeg xfade has no equivalent knobs — the filter builder
/// reports them as warnings instead of silently dropping them.
class TransitionInstance {
  TransitionInstance({
    required this.kind,
    required this.durationSeconds,
    this.direction = TransitionDirection.none,
    this.fadeThrough = FadeThrough.none,
    this.softness = 0,
    this.intensity = 1,
    this.easing = CubicBezierEasing.linear,
    this.audioCrossfade = true,
    this.audioCurve = AudioFadeCurve.tri,
    this.presetId,
    this.xfadeOverride,
  }) {
    if (!durationSeconds.isFinite || durationSeconds <= 0) {
      throw ArgumentError.value(
        durationSeconds,
        'durationSeconds',
        'must be finite and > 0',
      );
    }
    if (durationSeconds > maxDurationSeconds) {
      throw ArgumentError.value(
        durationSeconds,
        'durationSeconds',
        'must be <= $maxDurationSeconds',
      );
    }
    if (!softness.isFinite || softness < 0 || softness > 1) {
      throw ArgumentError.value(softness, 'softness', 'must be in [0, 1]');
    }
    if (!intensity.isFinite || intensity <= 0 || intensity > 4) {
      throw ArgumentError.value(intensity, 'intensity', 'must be in (0, 4]');
    }
    CubicBezierEasing.checked(easing.x1, easing.y1, easing.x2, easing.y2);
    _validateDirection();
    if (fadeThrough != FadeThrough.none && kind != TransitionKind.fade) {
      throw ArgumentError('fadeThrough only applies to fade transitions');
    }
    if (xfadeOverride != null &&
        !kXfadePrimitiveNames.contains(xfadeOverride)) {
      throw ArgumentError.value(
        xfadeOverride,
        'xfadeOverride',
        'unknown FFmpeg xfade primitive',
      );
    }
  }

  factory TransitionInstance.fromJson(Map<String, Object?> json) {
    T readEnum<T extends Enum>(String key, List<T> values, T fallback) {
      final raw = json[key];
      if (raw == null) return fallback;
      return values.firstWhere(
        (value) => value.name == raw,
        orElse: () => throw FormatException('unknown $key: $raw'),
      );
    }

    final kind = readEnum<TransitionKind>(
      'kind',
      TransitionKind.values,
      TransitionKind.fade,
    );
    if (json['kind'] == null) {
      throw const FormatException('transition needs a kind');
    }
    final duration = json['durationSeconds'];
    if (duration is! num) {
      throw FormatException(
        'transition needs numeric durationSeconds, got $duration',
      );
    }
    double readDouble(String key, double fallback) {
      final raw = json[key];
      if (raw == null) return fallback;
      if (raw is! num) {
        throw FormatException('transition.$key must be a number, got $raw');
      }
      return raw.toDouble();
    }

    final rawEasing = json['easing'];
    return TransitionInstance(
      kind: kind,
      durationSeconds: duration.toDouble(),
      direction: readEnum(
        'direction',
        TransitionDirection.values,
        TransitionDirection.none,
      ),
      fadeThrough: readEnum(
        'fadeThrough',
        FadeThrough.values,
        FadeThrough.none,
      ),
      softness: readDouble('softness', 0),
      intensity: readDouble('intensity', 1),
      easing: rawEasing is Map
          ? CubicBezierEasing.fromJson(
              rawEasing.map((key, value) => MapEntry(key.toString(), value)),
            )
          : CubicBezierEasing.linear,
      audioCrossfade: json['audioCrossfade'] != false,
      audioCurve: readEnum(
        'audioCurve',
        AudioFadeCurve.values,
        AudioFadeCurve.tri,
      ),
      presetId: json['presetId'] is String ? json['presetId'] as String : null,
      xfadeOverride: json['xfadeOverride'] is String
          ? json['xfadeOverride'] as String
          : null,
    );
  }

  /// Editor cap: a transition longer than this is a scene, not a transition.
  static const double maxDurationSeconds = 10;

  final TransitionKind kind;
  final double durationSeconds;
  final TransitionDirection direction;
  final FadeThrough fadeThrough;
  final double softness;
  final double intensity;
  final CubicBezierEasing easing;
  final bool audioCrossfade;
  final AudioFadeCurve audioCurve;

  /// Preset this instance came from, if any (for UI highlighting only).
  final String? presetId;

  /// Exact FFmpeg `xfade` primitive for pack transitions whose
  /// shape the [kind] families do not model (circle-open, diagonal
  /// sweep, squeeze...). Export uses it verbatim (allowlisted);
  /// preview blends the same window generically, which the sheet
  /// labels instead of pretending pixel parity.
  final String? xfadeOverride;

  void _validateDirection() {
    final valid = switch (kind) {
      TransitionKind.fade || TransitionKind.dissolve || TransitionKind.blur =>
        const <TransitionDirection>{TransitionDirection.none},
      TransitionKind.slide ||
      TransitionKind.wipe => const <TransitionDirection>{
        TransitionDirection.left,
        TransitionDirection.right,
        TransitionDirection.up,
        TransitionDirection.down,
      },
      TransitionKind.zoom => const <TransitionDirection>{
        TransitionDirection.inward,
        TransitionDirection.outward,
      },
      TransitionKind.spin => const <TransitionDirection>{
        TransitionDirection.clockwise,
        TransitionDirection.counterClockwise,
      },
    };
    if (!valid.contains(direction)) {
      throw ArgumentError(
        'direction ${direction.name} is not valid for ${kind.name} '
        '(valid: ${valid.map((d) => d.name).join(', ')})',
      );
    }
  }

  /// FFmpeg `xfade` transition name for this instance, or `null` when
  /// xfade has no equivalent (spin either way, zoom outward — xfade only
  /// ships `zoomin`). The filter builder decides how to handle `null`;
  /// it never guesses silently.
  String? get xfadeName => xfadeOverride ?? switch (kind) {
    TransitionKind.fade => switch (fadeThrough) {
      FadeThrough.none => 'fade',
      FadeThrough.black => 'fadeblack',
      FadeThrough.white => 'fadewhite',
    },
    TransitionKind.dissolve => 'dissolve',
    TransitionKind.blur => 'hblur',
    TransitionKind.slide => 'slide${direction.name}',
    TransitionKind.wipe => 'wipe${direction.name}',
    TransitionKind.zoom =>
      direction == TransitionDirection.inward ? 'zoomin' : null,
    TransitionKind.spin => null,
  };

  bool get hasDirectXfade => xfadeName != null;

  /// Eased progress `[0, 1]` at [elapsedSeconds] into the transition —
  /// the value the GPU preview shader consumes.
  double progressAt(double elapsedSeconds) {
    if (!elapsedSeconds.isFinite) {
      throw ArgumentError.value(
        elapsedSeconds,
        'elapsedSeconds',
        'must be finite',
      );
    }
    final raw = (elapsedSeconds / durationSeconds).clamp(0.0, 1.0);
    return easing.evaluate(raw).clamp(0.0, 1.0);
  }

  TransitionInstance copyWith({
    TransitionKind? kind,
    double? durationSeconds,
    TransitionDirection? direction,
    FadeThrough? fadeThrough,
    double? softness,
    double? intensity,
    CubicBezierEasing? easing,
    bool? audioCrossfade,
    AudioFadeCurve? audioCurve,
    String? presetId,
    String? xfadeOverride,
  }) => TransitionInstance(
    kind: kind ?? this.kind,
    durationSeconds: durationSeconds ?? this.durationSeconds,
    direction: direction ?? this.direction,
    fadeThrough: fadeThrough ?? this.fadeThrough,
    softness: softness ?? this.softness,
    intensity: intensity ?? this.intensity,
    easing: easing ?? this.easing,
    audioCrossfade: audioCrossfade ?? this.audioCrossfade,
    audioCurve: audioCurve ?? this.audioCurve,
    presetId: presetId ?? this.presetId,
    xfadeOverride: xfadeOverride ?? this.xfadeOverride,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.name,
    'durationSeconds': durationSeconds,
    'direction': direction.name,
    'fadeThrough': fadeThrough.name,
    'softness': softness,
    'intensity': intensity,
    'easing': easing.toJson(),
    'audioCrossfade': audioCrossfade,
    'audioCurve': audioCurve.name,
    if (presetId != null) 'presetId': presetId,
    if (xfadeOverride != null) 'xfadeOverride': xfadeOverride,
  };

  @override
  bool operator ==(Object other) =>
      other is TransitionInstance &&
      other.kind == kind &&
      other.durationSeconds == durationSeconds &&
      other.direction == direction &&
      other.fadeThrough == fadeThrough &&
      other.softness == softness &&
      other.intensity == intensity &&
      other.easing == easing &&
      other.audioCrossfade == audioCrossfade &&
      other.audioCurve == audioCurve &&
      other.presetId == presetId &&
      other.xfadeOverride == xfadeOverride;

  @override
  int get hashCode => Object.hash(
    kind,
    durationSeconds,
    direction,
    fadeThrough,
    softness,
    intensity,
    easing,
    audioCrossfade,
    audioCurve,
    presetId,
    xfadeOverride,
  );

  @override
  String toString() =>
      'TransitionInstance(${kind.name}, '
      '${direction.name}, ${durationSeconds}s)';
}

/// One entry in TongCut's own transition library.
class TransitionPreset {
  const TransitionPreset({
    required this.id,
    required this.name,
    required this.kind,
    this.direction = TransitionDirection.none,
    this.fadeThrough = FadeThrough.none,
    this.defaultDurationSeconds = 0.5,
    this.softness = 0,
    this.intensity = 1,
    this.easing = CubicBezierEasing.linear,
    required this.description,
  });

  final String id;
  final String name;
  final TransitionKind kind;
  final TransitionDirection direction;
  final FadeThrough fadeThrough;
  final double defaultDurationSeconds;
  final double softness;
  final double intensity;
  final CubicBezierEasing easing;
  final String description;

  /// Creates a placed instance, optionally overriding the duration.
  TransitionInstance instantiate({double? durationSeconds}) =>
      TransitionInstance(
        kind: kind,
        durationSeconds: durationSeconds ?? defaultDurationSeconds,
        direction: direction,
        fadeThrough: fadeThrough,
        softness: softness,
        intensity: intensity,
        easing: easing,
        presetId: id,
      );
}

/// TongCut's own transition presets. Names/parameters are original;
/// families (fade/slide/wipe…) are generic editing vocabulary.
const List<TransitionPreset> transitionPresets = <TransitionPreset>[
  TransitionPreset(
    id: 'tong-fade',
    name: 'Tong Fade',
    kind: TransitionKind.fade,
    description: 'Clean crossfade between clips.',
  ),
  TransitionPreset(
    id: 'dip-black',
    name: 'Dip to Black',
    kind: TransitionKind.fade,
    fadeThrough: FadeThrough.black,
    defaultDurationSeconds: 0.8,
    description: 'Fade out to black, then in from black.',
  ),
  TransitionPreset(
    id: 'dip-white',
    name: 'Dip to White',
    kind: TransitionKind.fade,
    fadeThrough: FadeThrough.white,
    defaultDurationSeconds: 0.8,
    description: 'Fade through white, flash-style.',
  ),
  TransitionPreset(
    id: 'tong-dissolve',
    name: 'Tong Dissolve',
    kind: TransitionKind.dissolve,
    defaultDurationSeconds: 0.7,
    description: 'Noisy dissolve; outgoing clip breaks up into the next.',
  ),
  TransitionPreset(
    id: 'slide-left',
    name: 'Slide Left',
    kind: TransitionKind.slide,
    direction: TransitionDirection.left,
    easing: CubicBezierEasing.easeInOut,
    description: 'New clip pushes the old one off to the left.',
  ),
  TransitionPreset(
    id: 'slide-right',
    name: 'Slide Right',
    kind: TransitionKind.slide,
    direction: TransitionDirection.right,
    easing: CubicBezierEasing.easeInOut,
    description: 'New clip pushes the old one off to the right.',
  ),
  TransitionPreset(
    id: 'slide-up',
    name: 'Slide Up',
    kind: TransitionKind.slide,
    direction: TransitionDirection.up,
    easing: CubicBezierEasing.easeInOut,
    description: 'New clip pushes the old one up and off.',
  ),
  TransitionPreset(
    id: 'slide-down',
    name: 'Slide Down',
    kind: TransitionKind.slide,
    direction: TransitionDirection.down,
    easing: CubicBezierEasing.easeInOut,
    description: 'New clip pushes the old one down and off.',
  ),
  TransitionPreset(
    id: 'wipe-left',
    name: 'Wipe Left',
    kind: TransitionKind.wipe,
    direction: TransitionDirection.left,
    softness: 0.15,
    description: 'Feathered edge wipes across to the left.',
  ),
  TransitionPreset(
    id: 'wipe-right',
    name: 'Wipe Right',
    kind: TransitionKind.wipe,
    direction: TransitionDirection.right,
    softness: 0.15,
    description: 'Feathered edge wipes across to the right.',
  ),
  TransitionPreset(
    id: 'wipe-up',
    name: 'Wipe Up',
    kind: TransitionKind.wipe,
    direction: TransitionDirection.up,
    softness: 0.15,
    description: 'Feathered edge wipes upward.',
  ),
  TransitionPreset(
    id: 'wipe-down',
    name: 'Wipe Down',
    kind: TransitionKind.wipe,
    direction: TransitionDirection.down,
    softness: 0.15,
    description: 'Feathered edge wipes downward.',
  ),
  TransitionPreset(
    id: 'zoom-in',
    name: 'Zoom In',
    kind: TransitionKind.zoom,
    direction: TransitionDirection.inward,
    defaultDurationSeconds: 0.6,
    easing: CubicBezierEasing.easeInOut,
    description: 'Punch into the next clip.',
  ),
  TransitionPreset(
    id: 'zoom-out',
    name: 'Zoom Out',
    kind: TransitionKind.zoom,
    direction: TransitionDirection.outward,
    defaultDurationSeconds: 0.6,
    easing: CubicBezierEasing.easeInOut,
    description:
        'Pull back to reveal the next clip. '
        'No direct FFmpeg xfade; export needs fallback (see builder).',
  ),
  TransitionPreset(
    id: 'blur-dissolve',
    name: 'Blur Dissolve',
    kind: TransitionKind.blur,
    defaultDurationSeconds: 0.7,
    intensity: 1.5,
    description: 'Outgoing clip blurs away into the next.',
  ),
  TransitionPreset(
    id: 'spin-clockwise',
    name: 'Spin Clockwise',
    kind: TransitionKind.spin,
    direction: TransitionDirection.clockwise,
    defaultDurationSeconds: 0.6,
    easing: CubicBezierEasing.easeInOut,
    description:
        'Rotating swirl into the next clip. '
        'No direct FFmpeg xfade; export needs fallback (see builder).',
  ),
  TransitionPreset(
    id: 'spin-counter',
    name: 'Spin Counter',
    kind: TransitionKind.spin,
    direction: TransitionDirection.counterClockwise,
    defaultDurationSeconds: 0.6,
    easing: CubicBezierEasing.easeInOut,
    description:
        'Counter-clockwise swirl into the next clip. '
        'No direct FFmpeg xfade; export needs fallback (see builder).',
  ),
];

/// Looks up a transition preset by [id]; throws [ArgumentError] if unknown.
TransitionPreset transitionPresetById(String id) {
  for (final preset in transitionPresets) {
    if (preset.id == id) return preset;
  }
  throw ArgumentError.value(id, 'id', 'unknown transition preset');
}
