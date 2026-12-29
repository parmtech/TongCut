/// Effect plugin host (slice 11): the registry this build
/// ships, TongCut's own sample plugin proving the API, and the
/// compiler from declarative plugin graph templates to the
/// same FFmpeg fragment chains preview (graph still) and
/// export both use.
///
/// Declarative only — see tongcut_core effect_plugin.dart for
/// the security contract. No code, filter string or path ever
/// comes from a project file or descriptor; every op compiles
/// from a fixed template with bounded numbers.
library;

import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_render/tongcut_render.dart' show formatFilterNumber;

/// TongCut's own sample plugin (own code, MIT like the app):
/// proves registration, typed params, graph-template compile
/// and preview=export through the public API surface.
core.EffectPluginDescriptor sampleEffectPlugin() => core.EffectPluginDescriptor(
  id: 'app.tongcut.sample',
  version: '1.0.0',
  displayName: 'TongCut Sample Effects',
  vendor: 'TongCut',
  apiVersion: const core.PluginApiVersion(1, 0),
  effects: [
    core.PluginEffectDescriptor(
      id: 'lemon-glow',
      label: 'Lemon glow',
      description:
          'Warm matte-lemon glow: warmth + saturation lift '
          'with a screen-blended soft glow (sample plugin).',
      params: [
        core.PluginParamDescriptor(
          id: 'warmth',
          label: 'Warmth',
          type: core.PluginParamType.number,
          defaultValue: 0.5,
          min: 0,
          max: 1,
        ),
        core.PluginParamDescriptor(
          id: 'glow',
          label: 'Glow',
          type: core.PluginParamType.number,
          defaultValue: 0.4,
          min: 0,
          max: 1,
        ),
      ],
      graph: [
        const core.PluginGraphOp(
          core.PluginGraphOpKind.warmth,
          bindings: {
            'amount': core.PluginBinding(paramId: 'warmth', scale: 0.6),
          },
        ),
        const core.PluginGraphOp(
          core.PluginGraphOpKind.hueSaturation,
          bindings: {
            'hueDegrees': core.PluginBinding.constant(0),
            'saturation': core.PluginBinding(
              paramId: 'warmth',
              scale: 0.3,
              constant: 1,
            ),
          },
        ),
        const core.PluginGraphOp(
          core.PluginGraphOpKind.screenGlow,
          bindings: {
            'sigma': core.PluginBinding(
              paramId: 'glow',
              scale: 14,
              constant: 2,
            ),
            'opacity': core.PluginBinding(paramId: 'glow', scale: 0.55),
          },
        ),
      ],
    ),
    core.PluginEffectDescriptor(
      id: 'soft-vignette',
      label: 'Soft vignette',
      description: 'Gentle darkened corners (sample plugin).',
      params: [
        core.PluginParamDescriptor(
          id: 'strength',
          label: 'Strength',
          type: core.PluginParamType.number,
          defaultValue: 0.5,
          min: 0,
          max: 1,
        ),
      ],
      graph: [
        const core.PluginGraphOp(
          core.PluginGraphOpKind.vignette,
          bindings: {
            'angleDivisor': core.PluginBinding(
              paramId: 'strength',
              scale: -3,
              constant: 6,
            ),
          },
        ),
      ],
    ),
  ],
);

/// Registry shipped in this build. Future bundled plugins
/// register here in code; nothing loads from files/network.
core.EffectPluginRegistry buildEffectPluginRegistry() =>
    core.EffectPluginRegistry(plugins: [sampleEffectPlugin()]);

/// Shared instance (registration is validated once at start).
final core.EffectPluginRegistry effectPluginRegistry =
    buildEffectPluginRegistry();

/// Plugin stack stored on [clip] (empty when absent). Throws
/// [FormatException] on unreadable data.
List<core.AppliedPluginEffect> pluginEffectsForClip(core.Clip clip) =>
    core.pluginEffectsFromProperties(clip.properties, clipLabel: clip.label);

/// Fail-soft variant for preview/UI labels.
List<core.AppliedPluginEffect> pluginEffectsForClipOrEmpty(core.Clip? clip) {
  if (clip == null) return const [];
  try {
    return pluginEffectsForClip(clip);
  } on FormatException {
    return const [];
  }
}

/// Resolutions for [clip]'s plugin stack (missing/incompatible
/// are labelled states, never throws for those).
List<core.PluginResolution> pluginResolutionsForClip(
  core.Clip clip, {
  core.EffectPluginRegistry? registry,
}) => (registry ?? effectPluginRegistry).resolveAll(
  pluginEffectsForClipOrEmpty(clip),
);

/// True when [clip] carries any plugin effect data.
bool hasPluginEffects(core.Clip clip) =>
    clip.properties[core.pluginEffectsProperty] != null;

String _n(double v) => formatFilterNumber(v);

double _slot(core.PluginGraphOp op, String slot, Map<String, Object?> params) {
  final range = core.pluginOpSlots[op.kind]![slot]!;
  final binding = op.bindings[slot];
  final value = binding == null ? range.$1 : binding.evaluate(params);
  if (!value.isFinite) {
    throw StateError(
      'Plugin op ${op.kind.name} slot "$slot" evaluated to a '
      'non-finite value; refusing to compile.',
    );
  }
  return value.clamp(range.$1, range.$2).toDouble();
}

/// Linear filter list for one op, or null for split/blend ops.
List<String>? _linearFilters(
  core.PluginGraphOp op,
  Map<String, Object?> params,
) => switch (op.kind) {
  core.PluginGraphOpKind.hueSaturation => [
    'hue=h=${_n(_slot(op, 'hueDegrees', params))}'
        ':s=${_n(_slot(op, 'saturation', params))}',
  ],
  core.PluginGraphOpKind.warmth => [
    // colorbalance: red up / blue down, shadows+highlights.
    () {
      final a = _slot(op, 'amount', params);
      return 'colorbalance=rs=${_n(0.12 * a)}:bs=${_n(-0.12 * a)}'
          ':rh=${_n(0.08 * a)}:bh=${_n(-0.08 * a)}';
    }(),
  ],
  core.PluginGraphOpKind.blur => [
    'gblur=sigma=${_n(_slot(op, 'sigma', params))}',
  ],
  core.PluginGraphOpKind.sharpen => [
    'unsharp=lx=5:ly=5:la=${_n(_slot(op, 'amount', params))}'
        ':cx=3:cy=3:ca=0',
  ],
  core.PluginGraphOpKind.vignette => [
    "vignette=angle='PI/${_n(_slot(op, 'angleDivisor', params))}'",
  ],
  core.PluginGraphOpKind.rgbShift => [
    () {
      final px = _slot(op, 'pixels', params).round();
      return 'rgbashift=rh=$px:bh=${-px}';
    }(),
  ],
  core.PluginGraphOpKind.pixelate => [
    () {
      final block = _slot(op, 'block', params).round().clamp(1, 64);
      return 'pixelize=w=$block:h=$block:planes=7';
    }(),
  ],
  core.PluginGraphOpKind.screenGlow || core.PluginGraphOpKind.invertMix => null,
};

/// Split/blend fragment for glow/invert ops (same blend
/// convention as effect_library: original on top,
/// all_opacity is the original's share).
List<String> _fragmentChains(
  core.PluginGraphOp op,
  Map<String, Object?> params,
  String input,
  String output,
  String scratch, {
  String? enable,
}) {
  final orig = '${scratch}orig';
  final fxIn = '${scratch}fxin';
  final fxOut = '${scratch}fxout';
  final enableArg = enable == null ? '' : ":enable='$enable'";
  final (List<String> branch, String mode, double opacity) = switch (op.kind) {
    core.PluginGraphOpKind.screenGlow => (
      ['gblur=sigma=${_n(_slot(op, 'sigma', params))}'],
      'screen',
      _slot(op, 'opacity', params),
    ),
    core.PluginGraphOpKind.invertMix => (
      ['lutrgb=r=negval:g=negval:b=negval'],
      'normal',
      _slot(op, 'opacity', params),
    ),
    _ => throw ArgumentError.value(op.kind, 'op', 'not a fragment op'),
  };
  return [
    '[$input]split=2[$orig][$fxIn]',
    '[$fxIn]${branch.join(',')}[$fxOut]',
    '[$orig][$fxOut]blend=all_mode=$mode'
        ':all_opacity=${_n((1 - opacity).clamp(0, 1).toDouble())}'
        '$enableArg[$output]',
  ];
}

/// FFmpeg chains applying [resolutions] (all must be ok) in
/// order from [inputLabel] to [outputLabel]. [enable] gates
/// the stack for effect-range clips. Empty stack returns a
/// single null chain. Throws [StateError] naming the plugin
/// when any resolution is missing/incompatible/invalid —
/// export refuses instead of silently dropping the effect.
List<String> pluginEffectChains(
  List<core.PluginResolution> resolutions, {
  required String inputLabel,
  required String outputLabel,
  required String scratchPrefix,
  String? enable,
}) {
  for (final resolution in resolutions) {
    if (!resolution.isOk) {
      throw StateError(
        '${resolution.detail} Remove the effect or install the '
        'plugin before exporting.',
      );
    }
  }
  if (resolutions.isEmpty) return ['[$inputLabel]null[$outputLabel]'];
  // Flatten ops across effects, keeping each effect's params.
  final ops = <(core.PluginGraphOp, Map<String, Object?>)>[
    for (final resolution in resolutions)
      for (final op in resolution.effect!.graph)
        (op, resolution.validatedParams),
  ];
  final chains = <String>[];
  var current = inputLabel;
  for (var i = 0; i < ops.length; i++) {
    final (op, params) = ops[i];
    final last = i == ops.length - 1;
    final out = last ? outputLabel : '${scratchPrefix}p$i';
    final linear = _linearFilters(op, params);
    if (linear != null) {
      final gated = enable == null
          ? linear
          : [for (final f in linear) "$f:enable='$enable'"];
      chains.add('[$current]${gated.join(',')}[$out]');
    } else {
      chains.addAll(
        _fragmentChains(
          op,
          params,
          current,
          out,
          '${scratchPrefix}f$i',
          enable: enable,
        ),
      );
    }
    current = out;
  }
  return chains;
}
