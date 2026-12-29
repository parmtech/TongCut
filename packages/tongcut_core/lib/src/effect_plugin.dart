import 'equality.dart';
import 'json_helpers.dart';

/// Effect plugin API (slice 11, blueprint row 1.12).
///
/// A plugin is a **declarative descriptor only**: an id, a
/// version, typed parameters, and a graph template built from
/// the allowlisted [PluginGraphOpKind] operations with numeric
/// parameter bindings. TongCut compiles the template through
/// the same render/fragment path as its own effects, so preview
/// and export agree.
///
/// Security contract (fail closed):
/// - **No dynamic code loading.** Project files and plugin
///   descriptors never carry executable code, filter strings,
///   file paths or shell/FFmpeg arguments. An op is an enum
///   value plus bounded numbers; anything else is rejected at
///   registration/parse time.
/// - Registration validates ids, versions, parameter ranges and
///   op bindings. Duplicate plugin ids are refused.
/// - A project records plugin id + version + effect id +
///   parameter values per applied effect. A missing or
///   incompatible plugin is an honest labelled state (preview
///   labels it not-applied; export refuses naming it) — never
///   a silent drop and never a guessed substitute.
/// - Version negotiation: the host supports API
///   [EffectPluginRegistry.supportedApiVersion]. A plugin
///   needing a different API major, or a newer minor than the
///   host, is incompatible. A plugin version newer than the
///   one a project recorded still resolves (parameters are
///   re-validated; unknown stored parameters refuse), and the
///   label says which version actually applied.

/// Plugin API version (major.minor). Minor bumps are additive.
class PluginApiVersion {
  const PluginApiVersion(this.major, this.minor);

  final int major;
  final int minor;

  static PluginApiVersion parse(String text, String field) {
    final match = RegExp(r'^(\d+)\.(\d+)$').firstMatch(text.trim());
    if (match == null) {
      throw FormatException(
        'Field "$field" must be an API version like "1.0", got: $text',
      );
    }
    return PluginApiVersion(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
    );
  }

  @override
  String toString() => '$major.$minor';

  @override
  bool operator ==(Object other) =>
      other is PluginApiVersion && other.major == major && other.minor == minor;

  @override
  int get hashCode => Object.hash(major, minor);
}

/// What a plugin effect can be applied to.
enum PluginCapability {
  /// Whole-frame video effect on a clip / overlay / range.
  videoEffect,
}

/// Parameter value kinds a plugin may declare.
enum PluginParamType { number, integer, boolean, choice }

/// One typed parameter of a plugin effect.
class PluginParamDescriptor {
  PluginParamDescriptor({
    required this.id,
    required this.label,
    required this.type,
    required this.defaultValue,
    this.min,
    this.max,
    this.options = const [],
  }) {
    if (!_idPattern.hasMatch(id)) {
      throw ArgumentError.value(id, 'id', 'Plugin param id must be [a-z0-9-]');
    }
    if (type == PluginParamType.number || type == PluginParamType.integer) {
      if (min == null || max == null || min! >= max!) {
        throw ArgumentError('Numeric plugin param "$id" needs min < max');
      }
      final value = (defaultValue as num?)?.toDouble();
      if (value == null || value < min! || value > max!) {
        throw ArgumentError(
          'Plugin param "$id" default $defaultValue outside $min..$max',
        );
      }
    }
    if (type == PluginParamType.choice &&
        (options.isEmpty || !options.contains(defaultValue))) {
      throw ArgumentError(
        'Choice plugin param "$id" default must be one of its options',
      );
    }
    if (type == PluginParamType.boolean && defaultValue is! bool) {
      throw ArgumentError('Boolean plugin param "$id" needs a bool default');
    }
  }

  static final _idPattern = RegExp(r'^[a-z][a-z0-9-]*$');

  final String id;
  final String label;
  final PluginParamType type;

  /// num / bool / String, per [type].
  final Object defaultValue;
  final double? min;
  final double? max;

  /// Allowed values for [PluginParamType.choice].
  final List<String> options;

  /// Validates one stored value; returns it normalized, or
  /// throws [FormatException] naming the parameter.
  Object validate(Object? value, String pluginId) {
    switch (type) {
      case PluginParamType.number:
        if (value is! num || value.isNaN || value.isInfinite) {
          throw FormatException(
            'Plugin "$pluginId" parameter "$id" must be a number, '
            'got: $value',
          );
        }
        final v = value.toDouble();
        if (v < min! || v > max!) {
          throw FormatException(
            'Plugin "$pluginId" parameter "$id" value $v outside '
            '$min..$max; refusing instead of clamping silently.',
          );
        }
        return v;
      case PluginParamType.integer:
        if (value is! num || value != value.roundToDouble()) {
          throw FormatException(
            'Plugin "$pluginId" parameter "$id" must be an integer, '
            'got: $value',
          );
        }
        final v = value.toInt();
        if (v < min! || v > max!) {
          throw FormatException(
            'Plugin "$pluginId" parameter "$id" value $v outside '
            '$min..$max; refusing instead of clamping silently.',
          );
        }
        return v;
      case PluginParamType.boolean:
        if (value is! bool) {
          throw FormatException(
            'Plugin "$pluginId" parameter "$id" must be true/false, '
            'got: $value',
          );
        }
        return value;
      case PluginParamType.choice:
        if (value is! String || !options.contains(value)) {
          throw FormatException(
            'Plugin "$pluginId" parameter "$id" must be one of '
            '${options.join(', ')}, got: $value',
          );
        }
        return value;
    }
  }
}

/// Allowlisted declarative graph operations. Each maps to one
/// LGPL-clean FFmpeg filter template in the app compiler; a
/// plugin can only pick from this list and bind bounded
/// numbers to it. There is deliberately no raw-filter op.
enum PluginGraphOpKind {
  /// hue=h=<degrees>:s=<saturation multiplier>
  hueSaturation,

  /// colorbalance warmth (red up / blue down in shadows+highlights)
  warmth,

  /// gblur sigma
  blur,

  /// unsharp amount
  sharpen,

  /// vignette angle divisor
  vignette,

  /// rgbashift horizontal pixels (red +, blue -)
  rgbShift,

  /// pixelize block size
  pixelate,

  /// Split/blend screen glow: gblur branch screen-blended.
  screenGlow,

  /// Split/blend normal mix with inverted branch.
  invertMix,
}

/// One graph operation with numeric bindings. A binding is
/// `value = constant + scale * paramValue` per named slot; the
/// app compiler clamps each slot to the op's safe range and
/// refuses non-finite results.
class PluginGraphOp {
  const PluginGraphOp(this.kind, {this.bindings = const {}});

  final PluginGraphOpKind kind;

  /// Slot name → binding. Slots per kind are documented in
  /// [pluginOpSlots]; unknown slots refuse registration.
  final Map<String, PluginBinding> bindings;
}

/// `constant + scale * params[paramId]` (paramId null = constant).
class PluginBinding {
  const PluginBinding({this.paramId, this.scale = 1, this.constant = 0});

  const PluginBinding.constant(double value)
    : paramId = null,
      scale = 0,
      constant = value;

  final String? paramId;
  final double scale;
  final double constant;

  double evaluate(Map<String, Object?> params) {
    final raw = paramId == null ? 0 : params[paramId!];
    final value = raw is num ? raw.toDouble() : 0.0;
    return constant + scale * value;
  }
}

/// Slots each op kind accepts, with safe ranges the compiler
/// enforces. Registration refuses bindings outside this table.
const Map<PluginGraphOpKind, Map<String, (double, double)>> pluginOpSlots = {
  PluginGraphOpKind.hueSaturation: {
    'hueDegrees': (-180, 180),
    'saturation': (0, 3),
  },
  PluginGraphOpKind.warmth: {'amount': (-1, 1)},
  PluginGraphOpKind.blur: {'sigma': (0, 50)},
  PluginGraphOpKind.sharpen: {'amount': (0, 3)},
  PluginGraphOpKind.vignette: {'angleDivisor': (2, 12)},
  PluginGraphOpKind.rgbShift: {'pixels': (-64, 64)},
  PluginGraphOpKind.pixelate: {'block': (1, 64)},
  PluginGraphOpKind.screenGlow: {'sigma': (0, 50), 'opacity': (0, 1)},
  PluginGraphOpKind.invertMix: {'opacity': (0, 1)},
};

/// One effect a plugin provides.
class PluginEffectDescriptor {
  PluginEffectDescriptor({
    required this.id,
    required this.label,
    required this.description,
    required this.params,
    required this.graph,
    this.capabilities = const {PluginCapability.videoEffect},
  }) {
    if (!PluginParamDescriptor._idPattern.hasMatch(id)) {
      throw ArgumentError.value(id, 'id', 'Plugin effect id must be [a-z0-9-]');
    }
    if (graph.isEmpty) {
      throw ArgumentError('Plugin effect "$id" has an empty graph');
    }
    final paramIds = <String>{};
    for (final param in params) {
      if (!paramIds.add(param.id)) {
        throw ArgumentError('Plugin effect "$id" repeats param "${param.id}"');
      }
    }
    for (final op in graph) {
      final slots = pluginOpSlots[op.kind]!;
      for (final entry in op.bindings.entries) {
        if (!slots.containsKey(entry.key)) {
          throw ArgumentError(
            'Plugin effect "$id" op ${op.kind.name} has unknown '
            'slot "${entry.key}" (allowed: ${slots.keys.join(', ')})',
          );
        }
        final binding = entry.value;
        if (!binding.scale.isFinite || !binding.constant.isFinite) {
          throw ArgumentError(
            'Plugin effect "$id" slot "${entry.key}" binding must be finite',
          );
        }
        if (binding.paramId != null && !paramIds.contains(binding.paramId)) {
          throw ArgumentError(
            'Plugin effect "$id" slot "${entry.key}" binds unknown '
            'param "${binding.paramId}"',
          );
        }
      }
    }
  }

  final String id;
  final String label;
  final String description;
  final List<PluginParamDescriptor> params;
  final List<PluginGraphOp> graph;
  final Set<PluginCapability> capabilities;

  PluginParamDescriptor? paramById(String id) {
    for (final param in params) {
      if (param.id == id) return param;
    }
    return null;
  }

  /// Default parameter values.
  Map<String, Object?> get defaults => {
    for (final param in params) param.id: param.defaultValue,
  };

  /// Validates stored [values] against this descriptor:
  /// unknown keys refuse, missing keys take defaults, every
  /// value is range/type checked. Returns the full value map.
  Map<String, Object?> validateParams(
    String pluginId,
    Map<String, Object?> values,
  ) {
    for (final key in values.keys) {
      if (paramById(key) == null) {
        throw FormatException(
          'Plugin "$pluginId" effect "$id" has unknown parameter '
          '"$key" (this plugin version does not declare it); '
          'refusing instead of dropping it silently.',
        );
      }
    }
    return {
      for (final param in params)
        param.id: values.containsKey(param.id)
            ? param.validate(values[param.id], pluginId)
            : param.defaultValue,
    };
  }
}

/// A registered plugin: identity + version + effects.
class EffectPluginDescriptor {
  EffectPluginDescriptor({
    required this.id,
    required this.version,
    required this.displayName,
    required this.vendor,
    required this.apiVersion,
    required this.effects,
  }) {
    if (!_pluginIdPattern.hasMatch(id)) {
      throw ArgumentError.value(
        id,
        'id',
        'Plugin id must be reverse-domain style, e.g. com.example.fx',
      );
    }
    if (!_versionPattern.hasMatch(version)) {
      throw ArgumentError.value(version, 'version', 'Must be like 1.2.3');
    }
    if (effects.isEmpty) {
      throw ArgumentError('Plugin "$id" declares no effects');
    }
    final seen = <String>{};
    for (final effect in effects) {
      if (!seen.add(effect.id)) {
        throw ArgumentError('Plugin "$id" repeats effect "${effect.id}"');
      }
    }
  }

  static final _pluginIdPattern = RegExp(
    r'^[a-z][a-z0-9]*(\.[a-z][a-z0-9-]*)+$',
  );
  static final _versionPattern = RegExp(r'^\d+\.\d+\.\d+$');

  /// Reverse-domain id, e.g. `app.tongcut.sample`.
  final String id;

  /// Plugin version `x.y.z`, recorded in projects that use it.
  final String version;
  final String displayName;
  final String vendor;

  /// Plugin API version this descriptor was written against.
  final PluginApiVersion apiVersion;
  final List<PluginEffectDescriptor> effects;

  PluginEffectDescriptor? effectById(String effectId) {
    for (final effect in effects) {
      if (effect.id == effectId) return effect;
    }
    return null;
  }
}

/// One applied plugin effect, as stored in clip properties
/// under [pluginEffectsProperty].
class AppliedPluginEffect {
  const AppliedPluginEffect({
    required this.pluginId,
    required this.pluginVersion,
    required this.effectId,
    this.params = const {},
  });

  final String pluginId;

  /// Version recorded when the effect was applied.
  final String pluginVersion;
  final String effectId;
  final Map<String, Object?> params;

  Map<String, Object?> toJson() => {
    'pluginId': pluginId,
    'pluginVersion': pluginVersion,
    'effectId': effectId,
    'params': params,
  };

  factory AppliedPluginEffect.fromJson(Map<String, Object?> json) {
    final rawParams = json['params'];
    return AppliedPluginEffect(
      pluginId: asString(json['pluginId'], 'pluginEffect.pluginId'),
      pluginVersion: asString(
        json['pluginVersion'],
        'pluginEffect.pluginVersion',
      ),
      effectId: asString(json['effectId'], 'pluginEffect.effectId'),
      params: rawParams == null
          ? const {}
          : asMap(rawParams, 'pluginEffect.params'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppliedPluginEffect &&
      other.pluginId == pluginId &&
      other.pluginVersion == pluginVersion &&
      other.effectId == effectId &&
      mapEquals(other.params, params);

  @override
  int get hashCode =>
      Object.hash(pluginId, pluginVersion, effectId, deepHash(params));
}

/// Clip property holding the applied plugin-effect stack.
const String pluginEffectsProperty = 'pluginEffects';

/// Parses the plugin stack stored on a clip's [properties].
/// Throws [FormatException] on unreadable data (export refuses;
/// preview labels it). Unknown plugin ids parse fine — they
/// resolve to the missing-plugin state, not a parse error.
List<AppliedPluginEffect> pluginEffectsFromProperties(
  Map<String, Object?> properties, {
  String clipLabel = '',
}) {
  final raw = properties[pluginEffectsProperty];
  if (raw == null) return const [];
  if (raw is! List) {
    throw FormatException(
      'Clip "$clipLabel" has unreadable plugin effect data; '
      'fix or remove its plugin effects before exporting.',
    );
  }
  return [
    for (final entry in raw)
      if (entry is Map)
        AppliedPluginEffect.fromJson(entry.cast<String, Object?>())
      else
        throw FormatException(
          'Clip "$clipLabel" has unreadable plugin effect data; '
          'fix or remove its plugin effects before exporting.',
        ),
  ];
}

/// Property map storing [stack] (null clears when empty).
Map<String, Object?> pluginEffectsProperties(List<AppliedPluginEffect> stack) =>
    {
      pluginEffectsProperty: stack.isEmpty
          ? null
          : [for (final e in stack) e.toJson()],
    };

/// Negotiation outcome for one applied effect.
enum PluginResolutionStatus {
  /// Registered, compatible, params valid: applies.
  ok,

  /// Plugin id not registered in this build.
  missing,

  /// Registered but API-incompatible, or effect id unknown.
  incompatible,

  /// Registered but stored params invalid for this version.
  invalidParams,
}

/// Resolution of one [AppliedPluginEffect] against a registry.
class PluginResolution {
  const PluginResolution({
    required this.applied,
    required this.status,
    required this.detail,
    this.plugin,
    this.effect,
    this.validatedParams = const {},
  });

  final AppliedPluginEffect applied;
  final PluginResolutionStatus status;

  /// Human-readable label, safe to show verbatim.
  final String detail;
  final EffectPluginDescriptor? plugin;
  final PluginEffectDescriptor? effect;

  /// Full validated parameter map when [status] is ok.
  final Map<String, Object?> validatedParams;

  bool get isOk => status == PluginResolutionStatus.ok;
}

/// Registry of effect plugins available in this build.
///
/// Plugins register in code (the app registers its own sample
/// plugin; future bundled plugins register the same way).
/// Nothing is loaded from project files or the network.
class EffectPluginRegistry {
  EffectPluginRegistry({Iterable<EffectPluginDescriptor> plugins = const []}) {
    for (final plugin in plugins) {
      register(plugin);
    }
  }

  /// Plugin API version this host implements.
  static const supportedApiVersion = PluginApiVersion(1, 0);

  final Map<String, EffectPluginDescriptor> _plugins = {};

  List<EffectPluginDescriptor> get plugins =>
      List.unmodifiable(_plugins.values);

  EffectPluginDescriptor? pluginById(String id) => _plugins[id];

  /// Registers [plugin]. Duplicate ids and API-incompatible
  /// descriptors are refused loudly at startup, not at export.
  void register(EffectPluginDescriptor plugin) {
    if (_plugins.containsKey(plugin.id)) {
      throw ArgumentError('Effect plugin "${plugin.id}" already registered');
    }
    final problem = apiIncompatibility(plugin);
    if (problem != null) {
      throw ArgumentError(problem);
    }
    _plugins[plugin.id] = plugin;
  }

  /// Why [plugin] cannot run on this host, or null if it can.
  static String? apiIncompatibility(EffectPluginDescriptor plugin) {
    final api = plugin.apiVersion;
    if (api.major != supportedApiVersion.major) {
      return 'Plugin "${plugin.id}" needs plugin API $api but this '
          'build supports $supportedApiVersion.';
    }
    if (api.minor > supportedApiVersion.minor) {
      return 'Plugin "${plugin.id}" needs plugin API $api but this '
          'build supports $supportedApiVersion; update TongCut.';
    }
    return null;
  }

  /// Negotiates one applied effect: presence, API version,
  /// effect id, parameter validity. Never throws for missing /
  /// incompatible plugins — that is a labelled state.
  PluginResolution resolve(AppliedPluginEffect applied) {
    final plugin = _plugins[applied.pluginId];
    if (plugin == null) {
      return PluginResolution(
        applied: applied,
        status: PluginResolutionStatus.missing,
        detail:
            'Missing plugin ${applied.pluginId} '
            'v${applied.pluginVersion} (${applied.effectId}) — '
            'not applied. Install the plugin or remove the effect.',
      );
    }
    final problem = apiIncompatibility(plugin);
    if (problem != null) {
      return PluginResolution(
        applied: applied,
        status: PluginResolutionStatus.incompatible,
        plugin: plugin,
        detail: '$problem Effect "${applied.effectId}" not applied.',
      );
    }
    final effect = plugin.effectById(applied.effectId);
    if (effect == null) {
      return PluginResolution(
        applied: applied,
        status: PluginResolutionStatus.incompatible,
        plugin: plugin,
        detail:
            'Plugin ${plugin.id} v${plugin.version} has no effect '
            '"${applied.effectId}" (project recorded '
            'v${applied.pluginVersion}) — not applied.',
      );
    }
    final Map<String, Object?> validated;
    try {
      validated = effect.validateParams(plugin.id, applied.params);
    } on FormatException catch (e) {
      return PluginResolution(
        applied: applied,
        status: PluginResolutionStatus.invalidParams,
        plugin: plugin,
        effect: effect,
        detail: '${e.message} Effect not applied.',
      );
    }
    return PluginResolution(
      applied: applied,
      status: PluginResolutionStatus.ok,
      plugin: plugin,
      effect: effect,
      validatedParams: validated,
      detail: plugin.version == applied.pluginVersion
          ? '${plugin.displayName} · ${effect.label} '
                'v${plugin.version}'
          : '${plugin.displayName} · ${effect.label} '
                'v${plugin.version} (project recorded '
                'v${applied.pluginVersion})',
    );
  }

  List<PluginResolution> resolveAll(List<AppliedPluginEffect> stack) => [
    for (final applied in stack) resolve(applied),
  ];
}

/// Short labels for preview layers, e.g.
/// `plugin:Lemon glow` or `plugin-missing:com.example.fx`.
String describePluginResolutions(List<PluginResolution> resolutions) => [
  for (final r in resolutions)
    switch (r.status) {
      PluginResolutionStatus.ok => 'plugin:${r.effect!.label}',
      PluginResolutionStatus.missing => 'plugin-missing:${r.applied.pluginId}',
      PluginResolutionStatus.incompatible =>
        'plugin-incompatible:${r.applied.pluginId}',
      PluginResolutionStatus.invalidParams =>
        'plugin-invalid:${r.applied.pluginId}',
    },
].join('+');
