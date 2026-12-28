import 'package:tongcut_core/tongcut_core.dart' as core;

/// Per-property text decoration (slice 6): stroke, shadow, glow and
/// background, each controlled individually on a text clip or on one
/// caption cue.
///
/// One model drives both renderers from the same stored properties:
/// the preview overlay (Flutter shadows + box) and export (FFmpeg
/// drawtext `borderw`/`bordercolor`, `shadowx`/`shadowy`/
/// `shadowcolor`, `box`/`boxcolor`/`boxborderw`, plus layered
/// wide-border drawtext passes behind the glyphs for glow, which
/// drawtext has no native option for). Sizes are fractions of canvas
/// height, like `fontSizeFraction`, so preview and every export tier
/// scale together. Opacity lives in each colour's alpha channel.
///
/// Legacy clips keep rendering exactly as before: caption presets
/// stored `captionStroke*` / `captionShadow*` / `textBox*` and plain
/// text stored only `textBox`; [TextDecoration.fromClip] reads those
/// as the same decoration, and [TextDecoration.toProperties] mirrors
/// the legacy keys back so older readers stay correct. Background
/// padding is null until the user sets it — null keeps the legacy
/// fixed 8px export box border / 8x4 preview padding byte-identical.
///
/// Unreadable stored data (wrong types, out-of-range sizes) throws
/// [FormatException]: export refuses honestly instead of silently
/// dropping a decoration. The preview uses
/// [textDecorationForClipOrNone], which falls back to no decoration
/// rather than crashing the editor on a hand-edited draft.
class TextDecoration {
  const TextDecoration({
    this.strokeEnabled = false,
    this.strokeWidthFraction = 0.004,
    this.strokeColorArgb = 0xFF000000,
    this.shadowEnabled = false,
    this.shadowXFraction = 0.003,
    this.shadowYFraction = 0.003,
    this.shadowColorArgb = 0x99000000,
    this.glowEnabled = false,
    this.glowRadiusFraction = 0.012,
    this.glowColorArgb = 0xFFE8E277,
    this.backgroundEnabled = false,
    this.backgroundColorArgb = 0x80000000,
    this.backgroundPaddingFraction,
  });

  static const TextDecoration none = TextDecoration();

  /// Slider/validation ranges (fractions of canvas height).
  static const double maxStrokeWidthFraction = 0.02;
  static const double maxShadowOffsetFraction = 0.03;
  static const double maxGlowRadiusFraction = 0.04;
  static const double maxBackgroundPaddingFraction = 0.04;

  final bool strokeEnabled;
  final double strokeWidthFraction;
  final int strokeColorArgb;

  final bool shadowEnabled;
  final double shadowXFraction;
  final double shadowYFraction;
  final int shadowColorArgb;

  final bool glowEnabled;
  final double glowRadiusFraction;
  final int glowColorArgb;

  final bool backgroundEnabled;
  final int backgroundColorArgb;

  /// Null = legacy fixed padding (see class doc).
  final double? backgroundPaddingFraction;

  bool get isActive =>
      (strokeEnabled && strokeWidthFraction > 0) ||
      (shadowEnabled && (shadowXFraction != 0 || shadowYFraction != 0)) ||
      (glowEnabled && glowRadiusFraction > 0) ||
      backgroundEnabled;

  TextDecoration copyWith({
    bool? strokeEnabled,
    double? strokeWidthFraction,
    int? strokeColorArgb,
    bool? shadowEnabled,
    double? shadowXFraction,
    double? shadowYFraction,
    int? shadowColorArgb,
    bool? glowEnabled,
    double? glowRadiusFraction,
    int? glowColorArgb,
    bool? backgroundEnabled,
    int? backgroundColorArgb,
    double? backgroundPaddingFraction,
  }) => TextDecoration(
    strokeEnabled: strokeEnabled ?? this.strokeEnabled,
    strokeWidthFraction: strokeWidthFraction ?? this.strokeWidthFraction,
    strokeColorArgb: strokeColorArgb ?? this.strokeColorArgb,
    shadowEnabled: shadowEnabled ?? this.shadowEnabled,
    shadowXFraction: shadowXFraction ?? this.shadowXFraction,
    shadowYFraction: shadowYFraction ?? this.shadowYFraction,
    shadowColorArgb: shadowColorArgb ?? this.shadowColorArgb,
    glowEnabled: glowEnabled ?? this.glowEnabled,
    glowRadiusFraction: glowRadiusFraction ?? this.glowRadiusFraction,
    glowColorArgb: glowColorArgb ?? this.glowColorArgb,
    backgroundEnabled: backgroundEnabled ?? this.backgroundEnabled,
    backgroundColorArgb: backgroundColorArgb ?? this.backgroundColorArgb,
    backgroundPaddingFraction:
        backgroundPaddingFraction ?? this.backgroundPaddingFraction,
  );

  /// Stored clip properties: the `text*` keys are authoritative;
  /// legacy caption/text keys are mirrored for older readers.
  Map<String, Object?> toProperties() => {
    'textStrokeEnabled': strokeEnabled,
    'textStrokeWidthFraction': strokeWidthFraction,
    'textStrokeColorArgb': strokeColorArgb,
    'textShadowEnabled': shadowEnabled,
    'textShadowXFraction': shadowXFraction,
    'textShadowYFraction': shadowYFraction,
    'textShadowColorArgb': shadowColorArgb,
    'textGlowEnabled': glowEnabled,
    'textGlowRadiusFraction': glowRadiusFraction,
    'textGlowColorArgb': glowColorArgb,
    'textBackgroundEnabled': backgroundEnabled,
    'textBackgroundColorArgb': backgroundColorArgb,
    'textBackgroundPaddingFraction': backgroundPaddingFraction,
    // Legacy mirrors (caption presets / plain text box).
    'captionStrokeWidthFraction': strokeEnabled ? strokeWidthFraction : 0.0,
    'captionStrokeColorArgb': strokeColorArgb,
    'captionShadowXFraction': shadowEnabled ? shadowXFraction : 0.0,
    'captionShadowYFraction': shadowEnabled ? shadowYFraction : 0.0,
    'captionShadowColorArgb': shadowColorArgb,
    'textBox': backgroundEnabled,
    'textBoxColorArgb': backgroundColorArgb,
  };

  /// Reads the decoration stored on [clip], falling back to the
  /// legacy caption-preset / text-box keys. Throws
  /// [FormatException] naming the clip on unreadable data.
  factory TextDecoration.fromClip(core.Clip clip) {
    final p = clip.properties;
    FormatException bad(String key, Object? value) => FormatException(
      'Text decoration on clip "${clip.label}" is unreadable: '
      '$key=$value. Fix or remove it before exporting.',
    );
    bool flag(String key, bool fallback) {
      final v = p[key];
      if (v == null) return fallback;
      if (v is bool) return v;
      throw bad(key, v);
    }

    double number(String key, double fallback, double min, double max) {
      final v = p[key];
      if (v == null) return fallback;
      if (v is! num || !v.isFinite || v < min || v > max) {
        throw bad(key, v);
      }
      return v.toDouble();
    }

    int argb(String key, int fallback) {
      final v = p[key];
      if (v == null) return fallback;
      if (v is! num || v != v.round() || v < 0 || v > 0xFFFFFFFF) {
        throw bad(key, v);
      }
      return v.toInt();
    }

    final legacyStrokeWidth = number(
      'captionStrokeWidthFraction',
      0,
      0,
      maxStrokeWidthFraction,
    );
    final legacyShadowX = number(
      'captionShadowXFraction',
      0,
      -maxShadowOffsetFraction,
      maxShadowOffsetFraction,
    );
    final legacyShadowY = number(
      'captionShadowYFraction',
      0,
      -maxShadowOffsetFraction,
      maxShadowOffsetFraction,
    );
    final strokeWidth = number(
      'textStrokeWidthFraction',
      legacyStrokeWidth > 0 ? legacyStrokeWidth : 0.004,
      0,
      maxStrokeWidthFraction,
    );
    final shadowX = number(
      'textShadowXFraction',
      legacyShadowX != 0 || legacyShadowY != 0 ? legacyShadowX : 0.003,
      -maxShadowOffsetFraction,
      maxShadowOffsetFraction,
    );
    final shadowY = number(
      'textShadowYFraction',
      legacyShadowX != 0 || legacyShadowY != 0 ? legacyShadowY : 0.003,
      -maxShadowOffsetFraction,
      maxShadowOffsetFraction,
    );
    final paddingRaw = p['textBackgroundPaddingFraction'];
    return TextDecoration(
      strokeEnabled: flag('textStrokeEnabled', legacyStrokeWidth > 0),
      strokeWidthFraction: strokeWidth,
      strokeColorArgb: argb(
        'textStrokeColorArgb',
        argb('captionStrokeColorArgb', 0xFF000000),
      ),
      shadowEnabled: flag(
        'textShadowEnabled',
        legacyShadowX != 0 || legacyShadowY != 0,
      ),
      shadowXFraction: shadowX,
      shadowYFraction: shadowY,
      shadowColorArgb: argb(
        'textShadowColorArgb',
        argb('captionShadowColorArgb', 0x99000000),
      ),
      glowEnabled: flag('textGlowEnabled', false),
      glowRadiusFraction: number(
        'textGlowRadiusFraction',
        0.012,
        0,
        maxGlowRadiusFraction,
      ),
      glowColorArgb: argb('textGlowColorArgb', 0xFFE8E277),
      backgroundEnabled: flag('textBackgroundEnabled', p['textBox'] == true),
      backgroundColorArgb: argb(
        'textBackgroundColorArgb',
        argb('textBoxColorArgb', 0x80000000),
      ),
      backgroundPaddingFraction: paddingRaw == null
          ? null
          : number(
              'textBackgroundPaddingFraction',
              0,
              0,
              maxBackgroundPaddingFraction,
            ),
    );
  }

  /// Short human summary for sheet/status copy.
  String describe() {
    final parts = <String>[
      if (strokeEnabled && strokeWidthFraction > 0) 'stroke',
      if (shadowEnabled && (shadowXFraction != 0 || shadowYFraction != 0))
        'shadow',
      if (glowEnabled && glowRadiusFraction > 0) 'glow',
      if (backgroundEnabled) 'background',
    ];
    return parts.isEmpty ? 'no decoration' : parts.join(' + ');
  }

  @override
  bool operator ==(Object other) =>
      other is TextDecoration &&
      other.strokeEnabled == strokeEnabled &&
      other.strokeWidthFraction == strokeWidthFraction &&
      other.strokeColorArgb == strokeColorArgb &&
      other.shadowEnabled == shadowEnabled &&
      other.shadowXFraction == shadowXFraction &&
      other.shadowYFraction == shadowYFraction &&
      other.shadowColorArgb == shadowColorArgb &&
      other.glowEnabled == glowEnabled &&
      other.glowRadiusFraction == glowRadiusFraction &&
      other.glowColorArgb == glowColorArgb &&
      other.backgroundEnabled == backgroundEnabled &&
      other.backgroundColorArgb == backgroundColorArgb &&
      other.backgroundPaddingFraction == backgroundPaddingFraction;

  @override
  int get hashCode => Object.hash(
    strokeEnabled,
    strokeWidthFraction,
    strokeColorArgb,
    shadowEnabled,
    shadowXFraction,
    shadowYFraction,
    shadowColorArgb,
    glowEnabled,
    glowRadiusFraction,
    glowColorArgb,
    backgroundEnabled,
    backgroundColorArgb,
    backgroundPaddingFraction,
  );
}

/// Export-facing read: unreadable decoration refuses the export.
TextDecoration textDecorationForClip(core.Clip clip) =>
    TextDecoration.fromClip(clip);

/// Preview-facing read: never crash the editor on a bad draft.
TextDecoration textDecorationForClipOrNone(core.Clip clip) {
  try {
    return TextDecoration.fromClip(clip);
  } on FormatException {
    return TextDecoration.none;
  }
}

/// True when a caption cue carries its own style overriding the
/// track preset (per-cue styling). Track-preset applies preserve
/// customized cues; resetting a cue clears this flag.
bool captionCueIsCustomized(core.Clip clip) =>
    clip.properties['captionCueStyleCustomized'] == true;
