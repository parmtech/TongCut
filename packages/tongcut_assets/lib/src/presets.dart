/// Filter presets, transitions and templates from the starter pack.
///
/// Presets are own numeric definitions. Filter chains use only LGPL
/// FFmpeg filters (`colorbalance`, `hue`, `curves`) — never the GPL
/// `eq` filter (see docs/LICENCES.md / J1). Transitions are own
/// timing/easing choices over generic FFmpeg `xfade` primitives.
library;

import 'dart:math' as math;

String _f(double value, [int places = 3]) {
  var text = value.toStringAsFixed(places);
  if (text.contains('.')) {
    text = text.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
  return text == '-0' ? '0' : text;
}

double _num(Map<String, Object?> json, String key, double fallback) {
  final value = json[key];
  return value is num ? value.toDouble() : fallback;
}

/// One own filter preset (colour grade).
class FilterPreset {
  /// Creates a preset; ranges are validated.
  FilterPreset({
    required this.id,
    required this.name,
    this.redShift = 0,
    this.greenShift = 0,
    this.blueShift = 0,
    this.hueDegrees = 0,
    this.saturation = 1,
    this.gamma = 1,
  }) {
    for (final shift in [redShift, greenShift, blueShift]) {
      if (shift < -1 || shift > 1 || !shift.isFinite) {
        throw ArgumentError('Colour shifts must be within -1..1');
      }
    }
    if (saturation < 0 || saturation > 3 || !saturation.isFinite) {
      throw ArgumentError.value(saturation, 'saturation', 'Within 0..3');
    }
    if (gamma < 0.2 || gamma > 3 || !gamma.isFinite) {
      throw ArgumentError.value(gamma, 'gamma', 'Within 0.2..3');
    }
    if (hueDegrees < -180 || hueDegrees > 180 || !hueDegrees.isFinite) {
      throw ArgumentError.value(hueDegrees, 'hueDegrees', 'Within -180..180');
    }
  }

  /// Preset id, e.g. `matte-lemon`.
  final String id;

  /// Display name.
  final String name;

  /// Midtone red shift -1..1 (colorbalance rs).
  final double redShift;

  /// Midtone green shift -1..1 (colorbalance gs).
  final double greenShift;

  /// Midtone blue shift -1..1 (colorbalance bs).
  final double blueShift;

  /// Hue rotation in degrees.
  final double hueDegrees;

  /// Saturation multiplier (0 = mono, 1 = unchanged).
  final double saturation;

  /// Gamma (1 = unchanged).
  final double gamma;

  /// Parses a `filters/<id>.json` document.
  factory FilterPreset.fromJson(Map<String, Object?> json) {
    final rawParams = json['params'];
    final params = rawParams is Map
        ? rawParams.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    return FilterPreset(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      redShift: _num(params, 'redShift', 0),
      greenShift: _num(params, 'greenShift', 0),
      blueShift: _num(params, 'blueShift', 0),
      hueDegrees: _num(params, 'hueDegrees', 0),
      saturation: _num(params, 'saturation', 1),
      gamma: _num(params, 'gamma', 1),
    );
  }

  /// FFmpeg filter chain for this grade at [intensity] 0..1
  /// (0 = `null`, i.e. unchanged; parameters lerp toward identity).
  String ffmpegFilter({double intensity = 1}) {
    if (intensity < 0 || intensity > 1 || !intensity.isFinite) {
      throw ArgumentError.value(intensity, 'intensity', 'Within 0..1');
    }
    if (intensity == 0) return 'null';
    double lerp(double identity, double target) =>
        identity + (target - identity) * intensity;
    final mid =
        math.pow(0.5, lerp(1, gamma)).toDouble().clamp(0.05, 0.95).toDouble();
    return 'colorbalance=rs=${_f(redShift * intensity)}'
        ':gs=${_f(greenShift * intensity)}'
        ':bs=${_f(blueShift * intensity)},'
        'hue=h=${_f(hueDegrees * intensity)}:s=${_f(lerp(1, saturation))},'
        "curves=all='0/0 0.5/${_f(mid)} 1/1'";
  }
}

/// FFmpeg xfade primitives the starter transitions may use.
const Set<String> kXfadePrimitives = {
  'fade',
  'dissolve',
  'wipeleft',
  'wiperight',
  'slideup',
  'slidedown',
  'circleopen',
  'circleclose',
  'pixelize',
  'radial',
  'smoothleft',
  'smoothright',
  'diagtl',
  'diagtr',
};

/// One own transition preset.
class TransitionPreset {
  /// Creates a transition; [xfade] must be a known primitive.
  TransitionPreset({
    required this.id,
    required this.name,
    required this.xfade,
    this.defaultDurationSeconds = 0.5,
    this.easing = 'easeInOut',
  }) {
    if (!kXfadePrimitives.contains(xfade)) {
      throw ArgumentError.value(xfade, 'xfade', 'Unknown xfade primitive');
    }
    if (defaultDurationSeconds <= 0 || defaultDurationSeconds > 5) {
      throw ArgumentError.value(
        defaultDurationSeconds,
        'defaultDurationSeconds',
        'Within (0, 5]',
      );
    }
  }

  /// Transition id, e.g. `fade-soft`.
  final String id;

  /// Display name.
  final String name;

  /// FFmpeg xfade primitive name.
  final String xfade;

  /// Default duration in seconds.
  final double defaultDurationSeconds;

  /// Easing name for preview animation (own timing choice).
  final String easing;

  /// Parses a `transitions/<id>.json` document.
  factory TransitionPreset.fromJson(Map<String, Object?> json) {
    return TransitionPreset(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      xfade: json['xfade'] as String? ?? '',
      defaultDurationSeconds: _num(json, 'defaultDurationSeconds', 0.5),
      easing: json['easing'] as String? ?? 'easeInOut',
    );
  }

  /// FFmpeg `xfade` filter for a join at [offsetSeconds] into the
  /// first clip. [durationSeconds] defaults to the preset duration.
  String ffmpegFilter({
    required double offsetSeconds,
    double? durationSeconds,
  }) {
    final duration = durationSeconds ?? defaultDurationSeconds;
    if (offsetSeconds < 0 || !offsetSeconds.isFinite) {
      throw ArgumentError.value(offsetSeconds, 'offsetSeconds', '>= 0');
    }
    if (duration <= 0 || duration > 5 || !duration.isFinite) {
      throw ArgumentError.value(duration, 'durationSeconds', 'Within (0, 5]');
    }
    return 'xfade=transition=$xfade'
        ':duration=${_f(duration)}:offset=${_f(offsetSeconds)}';
  }
}

/// One slot in a template (user fills it with their own media).
class TemplateSlot {
  /// Creates a slot.
  const TemplateSlot({
    required this.index,
    required this.durationSeconds,
    required this.transitionIn,
  });

  /// Slot position, 0-based.
  final int index;

  /// Slot duration in seconds.
  final double durationSeconds;

  /// Transition preset id entering this slot.
  final String transitionIn;
}

/// One own template: canvas + slot layout + grade + text slots.
/// No sample media is bundled; slots are user-filled placeholders.
class TemplateDef {
  /// Creates a template.
  TemplateDef({
    required this.id,
    required this.name,
    required this.canvas,
    required this.filterId,
    required this.textSlots,
    required this.slots,
  }) {
    if (slots.isEmpty) {
      throw ArgumentError('Template $id must have at least one slot');
    }
    if (!RegExp(r'^\d+:\d+$').hasMatch(canvas)) {
      throw ArgumentError.value(canvas, 'canvas', 'Expected W:H ratio');
    }
    for (final slot in slots) {
      if (slot.durationSeconds <= 0) {
        throw ArgumentError('Template $id slot durations must be > 0');
      }
    }
  }

  /// Template id, e.g. `reel-quick-9x16`.
  final String id;

  /// Display name.
  final String name;

  /// Canvas ratio, e.g. `9:16`.
  final String canvas;

  /// Filter preset id applied to the whole template.
  final String filterId;

  /// Named text placeholders, e.g. `title`, `caption`.
  final List<String> textSlots;

  /// Media slots in order.
  final List<TemplateSlot> slots;

  /// Total duration in seconds (slots are sequential).
  double get totalDurationSeconds =>
      slots.fold(0, (sum, slot) => sum + slot.durationSeconds);

  /// Canvas aspect ratio (width / height).
  double get aspectRatio {
    final parts = canvas.split(':');
    return int.parse(parts[0]) / int.parse(parts[1]);
  }

  /// Parses a `templates/<id>.json` document.
  factory TemplateDef.fromJson(Map<String, Object?> json) {
    final rawSlots = json['slots'];
    final rawTexts = json['textSlots'];
    return TemplateDef(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      canvas: json['canvas'] as String? ?? '',
      filterId: json['filterId'] as String? ?? '',
      textSlots: rawTexts is List
          ? [for (final t in rawTexts) t.toString()]
          : const [],
      slots: [
        if (rawSlots is List)
          for (final raw in rawSlots)
            if (raw is Map)
              TemplateSlot(
                index: raw['index'] is int ? raw['index'] as int : -1,
                durationSeconds: _num(
                  raw.map((k, v) => MapEntry(k.toString(), v)),
                  'durationSeconds',
                  0,
                ),
                transitionIn: raw['transitionIn'] as String? ?? '',
              ),
      ],
    );
  }

  /// Instantiates the template with the user's [slotMediaIds]
  /// (exactly one per slot) into a timeline skeleton map the editor
  /// can turn into clips. Starts are cumulative and sequential.
  Map<String, Object?> instantiate(List<String> slotMediaIds) {
    if (slotMediaIds.length != slots.length) {
      throw ArgumentError(
        'Template $id needs ${slots.length} media ids, '
        'got ${slotMediaIds.length}',
      );
    }
    if (slotMediaIds.any((id) => id.trim().isEmpty)) {
      throw ArgumentError('Slot media ids must not be empty');
    }
    var start = 0.0;
    final clips = <Map<String, Object?>>[];
    for (var i = 0; i < slots.length; i++) {
      clips.add({
        'slot': slots[i].index,
        'mediaId': slotMediaIds[i],
        'startSeconds': double.parse(start.toStringAsFixed(3)),
        'durationSeconds': slots[i].durationSeconds,
        'transitionIn': slots[i].transitionIn,
        'filterId': filterId,
      });
      start += slots[i].durationSeconds;
    }
    return {
      'templateId': id,
      'canvas': canvas,
      'filterId': filterId,
      'textSlots': textSlots,
      'totalDurationSeconds':
          double.parse(totalDurationSeconds.toStringAsFixed(3)),
      'clips': clips,
    };
  }
}
