/// S12 adjustment layers: a timed, opacity-weighted bundle of colour
/// tools applied over everything below it on the timeline.
///
/// Export plan honesty:
/// * Opacity is approximated by scaling every tool toward identity
///   (slider lerp), not by alpha-blending a graded copy. For most
///   tools the visual difference is small; for curves/LUT it is not
///   identical to a true mix. LUT intensity uses the real split/blend
///   graph when a graph fragment is requested (see lut.dart).
/// * Timeline `enable='between(t,...)'` is appended to filters that
///   support timeline editing. `lut3d` has no timeline support, so a
///   timed LUT layer produces a warning and the LUT applies for the
///   whole clip unless the caller segments the export.
/// * A mask on an adjustment layer (grade only inside the mask) needs a
///   split/blend graph, not a plain chain; the plan emits that graph
///   fragment separately and warns. Masked grading parity NOT RUN.
library;

import 'adjustment.dart';
import 'common.dart';
import 'curves.dart';
import 'hsl.dart';
import 'lut.dart';
import 'mask.dart';
import 'wheels.dart';

/// Result of building an export plan: plain chain filters plus any
/// graph fragments and warnings the caller must not ignore.
class LayerRenderPlan {
  const LayerRenderPlan({
    required this.filters,
    required this.graphFragments,
    required this.warnings,
  });

  /// Filters for a plain `-vf` chain (already timeline-gated).
  final List<String> filters;

  /// Filtergraph fragments (LUT intensity / masked grade) that need
  /// labelled inputs; not usable inside a plain chain.
  final List<String> graphFragments;

  final List<String> warnings;

  bool get isEmpty => filters.isEmpty && graphFragments.isEmpty;
}

class AdjustmentLayer {
  AdjustmentLayer({
    required this.id,
    this.name = '',
    required this.start,
    required this.end,
    this.enabled = true,
    double opacity = 1,
    ColourAdjustment? adjustment,
    HslAdjustments? hsl,
    this.curves = const CurveSet(),
    ColourWheels? wheels,
    this.lutPath,
    double lutIntensity = 1,
    this.mask,
  })  : opacity = checkRange(opacity, 0, 1, 'opacity'),
        lutIntensity = checkRange(lutIntensity, 0, 1, 'lutIntensity'),
        adjustment = adjustment ?? ColourAdjustment(),
        hsl = hsl ?? HslAdjustments(),
        wheels = wheels ?? ColourWheels() {
    if (id.isEmpty) {
      throw ArgumentError.value(id, 'id', 'must not be empty');
    }
    if (start.isNegative || end <= start) {
      throw ArgumentError(
        'layer range must satisfy 0 <= start < end, got $start..$end',
      );
    }
    if (lutPath != null && lutPath!.isEmpty) {
      throw ArgumentError.value(lutPath, 'lutPath', 'must not be empty');
    }
  }

  final String id;
  final String name;
  final Duration start;
  final Duration end;
  final bool enabled;
  final double opacity;
  final ColourAdjustment adjustment;
  final HslAdjustments hsl;
  final CurveSet curves;
  final ColourWheels wheels;

  /// Path to a .cube file at export time, or null for no LUT.
  final String? lutPath;
  final double lutIntensity;

  /// Optional mask limiting where the grade applies.
  final Mask? mask;

  bool get isIdentity =>
      adjustment.isIdentity &&
      hsl.isIdentity &&
      curves.isIdentity &&
      wheels.isIdentity &&
      lutPath == null;

  String get _enableExpression {
    final startSeconds = start.inMicroseconds / 1e6;
    final endSeconds = end.inMicroseconds / 1e6;
    return "enable='between(t,${fmtNum(startSeconds)},"
        "${fmtNum(endSeconds)})'";
  }

  /// Builds the export plan. Disabled / zero-opacity / identity layers
  /// produce an empty plan (no filters at all).
  LayerRenderPlan buildPlan() {
    if (!enabled || opacity == 0 || isIdentity) {
      return const LayerRenderPlan(
        filters: [],
        graphFragments: [],
        warnings: [],
      );
    }
    final warnings = <String>[];
    final graphFragments = <String>[];
    final filters = <String>[];

    final scaledAdjustment = adjustment.scaled(opacity);
    final scaledHsl = hsl.scaled(opacity);
    final scaledCurves = curves.scaled(opacity);
    final scaledWheels = wheels.scaled(opacity);

    filters.addAll(scaledAdjustment.toFfmpegFilters());
    filters.addAll(scaledHsl.toFfmpegFilters());
    final curveFilter = scaledCurves.toFfmpegFilter();
    if (curveFilter != null) filters.add(curveFilter);
    final wheelFilter = scaledWheels.toFfmpegFilter();
    if (wheelFilter != null) filters.add(wheelFilter);

    // Timeline-gate every chain filter (all of the above support the
    // enable option). Full-range layers still get gated: the caller
    // may trim the export window, and gating is harmless.
    final gated = [
      for (final filter in filters) '$filter:$_enableExpression',
    ];

    if (lutPath != null) {
      final effectiveIntensity = lutIntensity * opacity;
      if (effectiveIntensity < 1) {
        graphFragments.add(
          CubeLut.ffmpegGraphWithIntensity(
            inputLabel: 'in',
            outputLabel: 'out',
            path: lutPath!,
            intensity: effectiveIntensity,
            scratchPrefix: 'lut_$id',
          ),
        );
        warnings.add(
          'layer $id: LUT intensity $effectiveIntensity uses a '
          'split/blend graph fragment with placeholder labels in/out; '
          'rewire labels when composing the full graph',
        );
      } else {
        gated.add(CubeLut.ffmpegFilterForPath(lutPath!));
      }
      warnings.add(
        'layer $id: lut3d has no timeline enable support, so the LUT '
        'applies outside ${start.inMilliseconds}..'
        '${end.inMilliseconds}ms too unless the export is segmented',
      );
    }

    if (mask != null) {
      warnings.add(
        'layer $id: masked adjustment layers need a split/blend graph '
        '(grade one copy, mask it, overlay); the plain chain filters '
        'in this plan apply unmasked. Mask geq: '
        '${mask!.toFfmpegGeqFilter()}',
      );
    }

    if (opacity < 1) {
      warnings.add(
        'layer $id: opacity $opacity approximated by scaling tools '
        'toward identity, not alpha-blending a graded copy',
      );
    }

    return LayerRenderPlan(
      filters: gated,
      graphFragments: graphFragments,
      warnings: warnings,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'startMs': start.inMilliseconds,
        'endMs': end.inMilliseconds,
        'enabled': enabled,
        'opacity': opacity,
        'adjustment': adjustment.toJson(),
        'hsl': hsl.toJson(),
        'curves': curves.toJson(),
        'wheels': wheels.toJson(),
        if (lutPath != null) 'lutPath': lutPath,
        'lutIntensity': lutIntensity,
        if (mask != null) 'mask': mask!.toJson(),
      };

  factory AdjustmentLayer.fromJson(Map<String, Object?> json) {
    final id = json['id'];
    if (id is! String || id.isEmpty) {
      throw const FormatException('layer id must be a non-empty string');
    }
    Map<String, Object?> object(String key) {
      final raw = json[key];
      if (raw == null) return const {};
      if (raw is! Map<String, Object?>) {
        throw FormatException('layer field "$key" must be an object');
      }
      return raw;
    }

    int milliseconds(String key) {
      final raw = json[key];
      if (raw is! int) {
        throw FormatException('layer field "$key" must be int ms');
      }
      return raw;
    }

    final enabled = json['enabled'];
    if (enabled != null && enabled is! bool) {
      throw const FormatException('enabled must be a bool');
    }
    final lutPath = json['lutPath'];
    if (lutPath != null && lutPath is! String) {
      throw const FormatException('lutPath must be a string');
    }
    final maskJson = json['mask'];
    return AdjustmentLayer(
      id: id,
      name: json['name'] as String? ?? '',
      start: Duration(milliseconds: milliseconds('startMs')),
      end: Duration(milliseconds: milliseconds('endMs')),
      enabled: enabled as bool? ?? true,
      opacity: jsonDouble(json, 'opacity', 0, 1, fallback: 1),
      adjustment: ColourAdjustment.fromJson(object('adjustment')),
      hsl: HslAdjustments.fromJson(object('hsl')),
      curves: CurveSet.fromJson(object('curves')),
      wheels: ColourWheels.fromJson(object('wheels')),
      lutPath: lutPath as String?,
      lutIntensity: jsonDouble(json, 'lutIntensity', 0, 1, fallback: 1),
      mask: maskJson == null
          ? null
          : Mask.fromJson(maskJson as Map<String, Object?>),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AdjustmentLayer &&
      other.id == id &&
      other.name == name &&
      other.start == start &&
      other.end == end &&
      other.enabled == enabled &&
      other.opacity == opacity &&
      other.adjustment == adjustment &&
      other.hsl == hsl &&
      other.curves == curves &&
      other.wheels == wheels &&
      other.lutPath == lutPath &&
      other.lutIntensity == lutIntensity &&
      other.mask == mask;

  @override
  int get hashCode => Object.hash(
        id,
        name,
        start,
        end,
        enabled,
        opacity,
        adjustment,
        hsl,
        curves,
        wheels,
        lutPath,
        lutIntensity,
        mask,
      );
}

/// An ordered stack of adjustment layers (bottom first). Overlapping
/// layers are allowed and compose in stack order.
class AdjustmentStack {
  AdjustmentStack(List<AdjustmentLayer> layers)
      : layers = List.unmodifiable(layers) {
    final seen = <String>{};
    for (final layer in layers) {
      if (!seen.add(layer.id)) {
        throw ArgumentError('duplicate adjustment layer id "${layer.id}"');
      }
    }
  }

  final List<AdjustmentLayer> layers;

  /// Layers active at [time] (enabled and start <= t < end), in order.
  List<AdjustmentLayer> activeAt(Duration time) => [
        for (final layer in layers)
          if (layer.enabled && time >= layer.start && time < layer.end) layer,
      ];

  /// Merged plan for the whole stack, warnings concatenated.
  LayerRenderPlan buildPlan() {
    final filters = <String>[];
    final fragments = <String>[];
    final warnings = <String>[];
    for (final layer in layers) {
      final plan = layer.buildPlan();
      filters.addAll(plan.filters);
      fragments.addAll(plan.graphFragments);
      warnings.addAll(plan.warnings);
    }
    return LayerRenderPlan(
      filters: filters,
      graphFragments: fragments,
      warnings: warnings,
    );
  }

  List<Map<String, Object?>> toJson() =>
      [for (final layer in layers) layer.toJson()];

  factory AdjustmentStack.fromJson(List<Object?> json) => AdjustmentStack([
        for (final raw in json)
          if (raw is Map<String, Object?>)
            AdjustmentLayer.fromJson(raw)
          else
            throw const FormatException('stack entry must be an object'),
      ]);
}
