/// Adjustment layers: a timed clip on an effect track carrying a
/// full colour grade (adjustment / HSL / curves / colour wheels /
/// LUT — the identical [ColourGradeNode] a video clip carries)
/// that grades everything below it in track order for its range.
///
/// Storage: clip property `adjustmentLayer` =
/// `{enabled, opacity, grade}` (JSON-safe, round-trips the
/// `.tongcut` format; the clip's own start/duration is the layer
/// range, so trimming/moving the clip retimes the layer). The
/// grade tabs in the Filters sheet edit the layer grade when an
/// adjustment clip is selected — one grade model, one editor.
///
/// Export: a split/blend fragment (see [adjustmentExportChains])
/// grades one copy of the composited frame and blends it over
/// the original by [AdjustmentLayerSettings.opacity], gated to
/// the layer range by the blend's timeline `enable`. That is a
/// true opacity mix (not the tongcut_colour package model's
/// slider-scaling approximation) and it time-gates even a LUT,
/// which has no reliable timeline support of its own. The
/// original rides the blend's top input: with `enable` off,
/// FFmpeg `blend` passes its top input through, so outside the
/// range the frame is exactly the ungraded composite (measured
/// against real FFmpeg in tests).
///
/// Preview: the CPU still reference applies the same grade as a
/// post-transform stage mixed by opacity (tongcut_render
/// AdjustmentLayerPreview); grain / a second different LUT route
/// to the labelled FFmpeg graph still, which compiles this same
/// fragment. Overlay/text layers above the base are not
/// adjustment-graded in the still preview (export grades every
/// track below the layer) — labelled in the sheet and docs, the
/// same limit range effects carry.
library;

import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_render/tongcut_render.dart';

/// Clip property key carrying the adjustment-layer JSON.
const String adjustmentLayerProperty = 'adjustmentLayer';

/// One adjustment layer's settings. The range is the clip's.
class AdjustmentLayerSettings {
  const AdjustmentLayerSettings({
    this.enabled = true,
    this.opacity = 1,
    required this.grade,
  });

  final bool enabled;

  /// True blend opacity 0..1 (1 = full grade, 0 = no-op).
  final double opacity;

  /// The full grade applied to everything below the layer.
  final ColourGradeNode grade;

  /// Nothing to composite (disabled, transparent or identity).
  bool get isNoOp => !enabled || opacity <= 0 || grade.isIdentity;

  AdjustmentLayerSettings copyWith({
    bool? enabled,
    double? opacity,
    ColourGradeNode? grade,
  }) => AdjustmentLayerSettings(
    enabled: enabled ?? this.enabled,
    opacity: opacity ?? this.opacity,
    grade: grade ?? this.grade,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'opacity': opacity,
    'grade': grade.toJson(),
  };

  factory AdjustmentLayerSettings.fromJson(Map<String, Object?> json) {
    final enabled = json['enabled'];
    if (enabled != null && enabled is! bool) {
      throw const FormatException('adjustmentLayer.enabled must be a bool');
    }
    final opacity = json['opacity'];
    if (opacity != null && (opacity is! num || opacity < 0 || opacity > 1)) {
      throw FormatException(
        'adjustmentLayer.opacity must be in 0..1, got $opacity',
      );
    }
    final rawGrade = json['grade'];
    if (rawGrade != null && rawGrade is! Map) {
      throw FormatException(
        'adjustmentLayer.grade must be an object, got ${rawGrade.runtimeType}',
      );
    }
    return AdjustmentLayerSettings(
      enabled: enabled as bool? ?? true,
      opacity: (opacity as num?)?.toDouble() ?? 1,
      grade: rawGrade == null
          ? ColourGradeNode()
          : ColourGradeNode.fromJson(
              (rawGrade as Map).map((k, v) => MapEntry(k.toString(), v)),
            ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AdjustmentLayerSettings &&
      other.enabled == enabled &&
      other.opacity == opacity &&
      other.grade == grade;

  @override
  int get hashCode => Object.hash(enabled, opacity, grade);
}

/// True when [clip] is an adjustment-layer clip.
bool isAdjustmentClip(core.Clip? clip) =>
    clip != null && clip.properties.containsKey(adjustmentLayerProperty);

/// Settings stored on [clip], null when it is not an adjustment
/// clip. Throws [FormatException] on unreadable data — export
/// refuses with the reason; the editor fails closed with a
/// status note. Never silently pretend the layer applied.
AdjustmentLayerSettings? adjustmentLayerForClip(core.Clip? clip) {
  final raw = clip?.properties[adjustmentLayerProperty];
  if (raw == null) return null;
  if (raw is Map) {
    return AdjustmentLayerSettings.fromJson(
      raw.map((k, v) => MapEntry(k.toString(), v)),
    );
  }
  throw FormatException(
    'clip adjustmentLayer property must be an object, '
    'got ${raw.runtimeType}',
  );
}

/// Fail-soft read for UI/preview lists: null when absent or
/// unreadable (callers that must not fake it check separately).
AdjustmentLayerSettings? adjustmentLayerForClipOrNull(core.Clip? clip) {
  try {
    return adjustmentLayerForClip(clip);
  } on Object {
    return null;
  }
}

/// Starter grade for a freshly added layer, so adding one is
/// visibly doing something the user can then shape or reset:
/// teal-leaning lift, warm gain, a touch of saturation. Own
/// values, no external look copied.
ColourGradeNode starterAdjustmentGrade() => ColourGradeNode(
  adjustment: colour.ColourAdjustment(saturation: 15),
  wheels: colour.ColourWheels(
    lift: colour.ColourWheel(x: -0.3, y: 0.15),
    gain: colour.ColourWheel(x: 0.3, y: -0.05),
  ),
);

/// FFmpeg chains compositing [settings] over the frame on
/// [inputLabel], producing [outputLabel], gated to
/// [start]..[end] (export-time seconds already resolved by the
/// caller; a still preview passes a range covering t=0).
///
/// Shape: split the composite, grade one copy (linear grade
/// chain + LUT fragment at its own intensity), then
/// `blend=all_mode=normal:all_opacity=<1-opacity>` with the
/// original on top and `enable='between(t,start,end)'` — see
/// the library comment for why the original is on top. Returns
/// an empty list for a no-op layer.
List<String> adjustmentExportChains(
  AdjustmentLayerSettings settings, {
  required String inputLabel,
  required String outputLabel,
  required String scratchPrefix,
  required double startSeconds,
  required double endSeconds,
}) {
  if (settings.isNoOp) return const [];
  final grade = settings.grade;
  final orig = '${scratchPrefix}orig';
  final gradedIn = '${scratchPrefix}gin';
  final gradedMid = '${scratchPrefix}gmid';
  final gradedOut = '${scratchPrefix}gout';
  final linear = grade.toFfmpegFilters(includeLut: false);
  final chains = <String>[
    '[$inputLabel]split=2[$orig][$gradedIn]',
    '[$gradedIn]${linear.isEmpty ? 'null' : linear.join(',')}[$gradedMid]',
  ];
  if (grade.hasLut) {
    // LUT at its own intensity inside the graded copy; the
    // layer opacity + range gating happen at the outer blend,
    // so a partial LUT never leaks outside the layer range.
    final lutGrade = grade.lutIntensity >= 1
        ? null
        : grade.lutGraphFragment(
            inputLabel: gradedMid,
            outputLabel: gradedOut,
            scratchPrefix: '${scratchPrefix}lut',
          );
    chains.add(
      lutGrade ?? '[$gradedMid]${grade.toFfmpegFilters().last}[$gradedOut]',
    );
  } else {
    chains.add('[$gradedMid]null[$gradedOut]');
  }
  final blendOpacity = formatFilterNumber(1 - settings.opacity);
  chains.add(
    '[$orig][$gradedOut]blend=all_mode=normal'
    ':all_opacity=$blendOpacity'
    ":enable='between(t,${formatFilterNumber(startSeconds)},"
    "${formatFilterNumber(endSeconds)})'[$outputLabel]",
  );
  return chains;
}
