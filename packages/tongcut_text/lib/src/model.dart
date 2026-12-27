/// Shared value types for TongCut text (S9): colour, font reference,
/// stroke/shadow/glow/background effects, alignment and in/out animation.
///
/// All constructors validate eagerly and throw [ArgumentError] naming the
/// offending field. Nothing here renders text.
library;

/// Throws [ArgumentError] unless [value] is finite and in [min]..[max].
void checkRange(String field, double value, double min, double max) {
  if (!value.isFinite || value < min || value > max) {
    throw ArgumentError.value(
      value,
      field,
      'must be finite and between $min and $max',
    );
  }
}

/// Throws [ArgumentError] unless [value] is finite and > 0.
void checkPositive(String field, double value) {
  if (!value.isFinite || value <= 0) {
    throw ArgumentError.value(value, field, 'must be finite and > 0');
  }
}

/// Throws [ArgumentError] unless [value] is finite and >= 0.
void checkNonNegative(String field, double value) {
  if (!value.isFinite || value < 0) {
    throw ArgumentError.value(value, field, 'must be finite and >= 0');
  }
}

/// Throws [ArgumentError] unless [id] is non-empty after trimming.
String checkId(String field, String id) {
  if (id.trim().isEmpty) {
    throw ArgumentError.value(id, field, 'must not be empty');
  }
  return id;
}

/// Validates a [start]/[end] pair: start >= 0 and end > start.
/// [end] is exclusive everywhere in this package.
void checkTimeRange(String owner, Duration start, Duration end) {
  if (start.isNegative) {
    throw ArgumentError.value(start, 'start', '$owner start must be >= 0');
  }
  if (end <= start) {
    throw ArgumentError.value(
      end,
      'end',
      '$owner end must be after start ($start)',
    );
  }
}

/// An ARGB colour (alpha in the top byte), e.g. Matte Lemon `0xFFE8E277`.
class TextColor {
  const TextColor(this.argb);

  const TextColor.rgb(int r, int g, int b)
      : argb = 0xFF000000 | (r << 16) | (g << 8) | b;

  const TextColor.argb(int a, int r, int g, int b)
      : argb = (a << 24) | (r << 16) | (g << 8) | b;

  /// Parses `#RRGGBB` or `#AARRGGBB` (the `#` is optional).
  factory TextColor.parse(String hex) {
    final cleaned = hex.trim().replaceFirst('#', '');
    if (cleaned.length != 6 && cleaned.length != 8) {
      throw FormatException('expected #RRGGBB or #AARRGGBB', hex);
    }
    final value = int.tryParse(cleaned, radix: 16);
    if (value == null) {
      throw FormatException('not a hex colour', hex);
    }
    return TextColor(cleaned.length == 6 ? 0xFF000000 | value : value);
  }

  factory TextColor.fromJson(String json) => TextColor.parse(json);

  static const TextColor white = TextColor(0xFFFFFFFF);
  static const TextColor black = TextColor(0xFF000000);
  static const TextColor transparent = TextColor(0x00000000);

  /// TongCut brand Matte Lemon.
  static const TextColor matteLemon = TextColor(0xFFE8E277);

  final int argb;

  int get a => (argb >> 24) & 0xFF;
  int get r => (argb >> 16) & 0xFF;
  int get g => (argb >> 8) & 0xFF;
  int get b => argb & 0xFF;

  /// Alpha as 0.0 (transparent) .. 1.0 (opaque).
  double get alpha01 => a / 255.0;

  TextColor withOpacity(double opacity) {
    checkRange('opacity', opacity, 0, 1);
    return TextColor.argb((opacity * 255).round(), r, g, b);
  }

  /// `#AARRGGBB`, uppercase.
  String toHex() => '#${argb.toRadixString(16).padLeft(8, '0').toUpperCase()}';

  String toJson() => toHex();

  /// FFmpeg colour syntax `0xRRGGBB@alpha` (alpha omitted when opaque).
  String toFfmpeg() {
    final rgb = (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0');
    if (a == 0xFF) {
      return '0x${rgb.toUpperCase()}';
    }
    return '0x${rgb.toUpperCase()}@${alpha01.toStringAsFixed(3)}';
  }

  /// ASS subtitle colour `&HAABBGGRR`. ASS alpha is inverted:
  /// `00` is opaque, `FF` is transparent.
  String toAss() {
    String byte(int v) => v.toRadixString(16).padLeft(2, '0').toUpperCase();
    return '&H${byte(0xFF - a)}${byte(b)}${byte(g)}${byte(r)}';
  }

  /// CSS `rgba(r, g, b, alpha)` for WebVTT STYLE blocks.
  String toCss() => 'rgba($r, $g, $b, ${alpha01.toStringAsFixed(3)})';

  @override
  bool operator ==(Object other) => other is TextColor && other.argb == argb;

  @override
  int get hashCode => argb.hashCode;

  @override
  String toString() => 'TextColor(${toHex()})';
}

/// Where a font comes from. Bundled fonts ship with the app; user files
/// are imported by the user and must never be assumed redistributable.
enum FontSource { bundled, system, userFile }

/// A reference to a font family (not a loaded font — rendering is the
/// platform layer's job and is NOT RUN in S9).
class FontRef {
  FontRef({
    required String family,
    this.weight = 400,
    this.italic = false,
    this.filePath,
    List<String> fallbacks = const [],
    this.source = FontSource.system,
  })  : family = checkId('family', family),
        fallbacks = List.unmodifiable(fallbacks) {
    if (weight < 100 || weight > 900) {
      throw ArgumentError.value(weight, 'weight', 'must be 100..900');
    }
    if (source == FontSource.userFile &&
        (filePath == null || filePath!.trim().isEmpty)) {
      throw ArgumentError('userFile fonts require a filePath');
    }
  }

  factory FontRef.fromJson(Map<String, Object?> json) {
    final sourceName = json['source'] as String? ?? 'system';
    final source = FontSource.values.where((s) => s.name == sourceName);
    if (source.isEmpty) {
      throw FormatException('unknown font source: $sourceName');
    }
    return FontRef(
      family: json['family'] as String? ?? '',
      weight: (json['weight'] as num?)?.toInt() ?? 400,
      italic: json['italic'] as bool? ?? false,
      filePath: json['filePath'] as String?,
      fallbacks: [
        for (final f in (json['fallbacks'] as List<Object?>? ?? const []))
          f as String,
      ],
      source: source.first,
    );
  }

  final String family;

  /// 100 (thin) .. 900 (black); 400 regular, 700 bold.
  final int weight;
  final bool italic;

  /// Path to a font file when known (bundled asset path or user import).
  /// Preferred by the FFmpeg builder over family lookup.
  final String? filePath;

  /// Fallback families in order, e.g. for mixed Gurmukhi/Latin text.
  final List<String> fallbacks;
  final FontSource source;

  bool get isBold => weight >= 600;

  Map<String, Object?> toJson() => {
        'family': family,
        'weight': weight,
        'italic': italic,
        if (filePath != null) 'filePath': filePath,
        'fallbacks': fallbacks,
        'source': source.name,
      };

  @override
  bool operator ==(Object other) =>
      other is FontRef &&
      other.family == family &&
      other.weight == weight &&
      other.italic == italic &&
      other.filePath == filePath &&
      other.source == source &&
      _listEq(other.fallbacks, fallbacks);

  @override
  int get hashCode => Object.hash(
        family,
        weight,
        italic,
        filePath,
        source,
        Object.hashAll(fallbacks),
      );

  @override
  String toString() => 'FontRef($family, w$weight${italic ? ', italic' : ''})';
}

bool _listEq<T>(List<T> a, List<T> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

/// Recommended bundled font for Gurmukhi/Punjabi text.
///
/// NOT RUN in S9: no font asset is bundled by this package and the licence
/// has not been re-verified here. Before shipping, bundle **Noto Sans
/// Gurmukhi** (Google Noto, SIL Open Font License 1.1 — freely
/// redistributable with the licence text included) and confirm the exact
/// release/licence file at bundle time. Do not bundle a system Punjabi
/// font from macOS/Windows; those are not licensed for redistribution.
final FontRef recommendedGurmukhiFont = FontRef(
  family: 'Noto Sans Gurmukhi',
  source: FontSource.bundled,
  fallbacks: const ['Noto Sans', 'sans-serif'],
);

/// Human-readable licensing flag, surfaced in the README and reports.
const String gurmukhiFontLicensingNote =
    'Bundle Noto Sans Gurmukhi (SIL OFL 1.1) for Punjabi/Gurmukhi text, '
    'shipping the OFL licence text with the app. NOT RUN in S9: asset not '
    'bundled and licence not re-verified in this package; verify the exact '
    'font release and licence before distribution.';

/// Horizontal alignment of text lines within their box.
enum TextAlignment { left, center, right, justify }

/// Outline drawn around glyphs.
class TextStroke {
  TextStroke({required this.widthPx, this.color = TextColor.black}) {
    checkNonNegative('widthPx', widthPx);
  }

  factory TextStroke.fromJson(Map<String, Object?> json) => TextStroke(
        widthPx: (json['widthPx'] as num?)?.toDouble() ?? 0,
        color: TextColor.parse(json['color'] as String? ?? '#FF000000'),
      );

  final double widthPx;
  final TextColor color;

  bool get isVisible => widthPx > 0 && color.a > 0;

  Map<String, Object?> toJson() => {
        'widthPx': widthPx,
        'color': color.toJson(),
      };

  @override
  bool operator ==(Object other) =>
      other is TextStroke && other.widthPx == widthPx && other.color == color;

  @override
  int get hashCode => Object.hash(widthPx, color);
}

/// Offset drop shadow. [blurPx] is honoured by GPU preview; FFmpeg
/// drawtext has no shadow blur, so the builder warns when it is > 0.
class TextShadow {
  TextShadow({
    this.offsetXPx = 2,
    this.offsetYPx = 2,
    this.blurPx = 0,
    this.color = const TextColor(0x99000000),
  }) {
    if (!offsetXPx.isFinite || !offsetYPx.isFinite) {
      throw ArgumentError('shadow offsets must be finite');
    }
    checkNonNegative('blurPx', blurPx);
  }

  factory TextShadow.fromJson(Map<String, Object?> json) => TextShadow(
        offsetXPx: (json['offsetXPx'] as num?)?.toDouble() ?? 2,
        offsetYPx: (json['offsetYPx'] as num?)?.toDouble() ?? 2,
        blurPx: (json['blurPx'] as num?)?.toDouble() ?? 0,
        color: TextColor.parse(json['color'] as String? ?? '#99000000'),
      );

  final double offsetXPx;
  final double offsetYPx;
  final double blurPx;
  final TextColor color;

  bool get isVisible => color.a > 0 && (offsetXPx != 0 || offsetYPx != 0);

  Map<String, Object?> toJson() => {
        'offsetXPx': offsetXPx,
        'offsetYPx': offsetYPx,
        'blurPx': blurPx,
        'color': color.toJson(),
      };

  @override
  bool operator ==(Object other) =>
      other is TextShadow &&
      other.offsetXPx == offsetXPx &&
      other.offsetYPx == offsetYPx &&
      other.blurPx == blurPx &&
      other.color == color;

  @override
  int get hashCode => Object.hash(offsetXPx, offsetYPx, blurPx, color);
}

/// Soft halo around glyphs. FFmpeg drawtext has no glow; the builder
/// reports it as an unrepresented-effect warning rather than faking it.
class TextGlow {
  TextGlow({required this.radiusPx, required this.color}) {
    checkNonNegative('radiusPx', radiusPx);
  }

  factory TextGlow.fromJson(Map<String, Object?> json) => TextGlow(
        radiusPx: (json['radiusPx'] as num?)?.toDouble() ?? 0,
        color: TextColor.parse(json['color'] as String? ?? '#FFFFFFFF'),
      );

  final double radiusPx;
  final TextColor color;

  bool get isVisible => radiusPx > 0 && color.a > 0;

  Map<String, Object?> toJson() => {
        'radiusPx': radiusPx,
        'color': color.toJson(),
      };

  @override
  bool operator ==(Object other) =>
      other is TextGlow && other.radiusPx == radiusPx && other.color == color;

  @override
  int get hashCode => Object.hash(radiusPx, color);
}

/// Box painted behind the text. [cornerRadiusPx] is GPU-preview only;
/// FFmpeg drawtext boxes are square-cornered (builder warns).
class TextBackground {
  TextBackground({
    required this.color,
    this.paddingPx = 8,
    this.cornerRadiusPx = 0,
  }) {
    checkNonNegative('paddingPx', paddingPx);
    checkNonNegative('cornerRadiusPx', cornerRadiusPx);
  }

  factory TextBackground.fromJson(Map<String, Object?> json) => TextBackground(
        color: TextColor.parse(json['color'] as String? ?? '#99000000'),
        paddingPx: (json['paddingPx'] as num?)?.toDouble() ?? 8,
        cornerRadiusPx: (json['cornerRadiusPx'] as num?)?.toDouble() ?? 0,
      );

  final TextColor color;
  final double paddingPx;
  final double cornerRadiusPx;

  bool get isVisible => color.a > 0;

  Map<String, Object?> toJson() => {
        'color': color.toJson(),
        'paddingPx': paddingPx,
        'cornerRadiusPx': cornerRadiusPx,
      };

  @override
  bool operator ==(Object other) =>
      other is TextBackground &&
      other.color == color &&
      other.paddingPx == paddingPx &&
      other.cornerRadiusPx == cornerRadiusPx;

  @override
  int get hashCode => Object.hash(color, paddingPx, cornerRadiusPx);
}

/// In/out animation kinds (TongCut's own presets; see animation.dart
/// for the shared preview evaluator and FFmpeg expression builder).
/// [pop] is the legacy name for a scale-in and evaluates exactly like
/// [scale]; [bounce] hops with a decaying sine; [typewriter] reveals
/// (in) or erases (out) grapheme clusters step by step.
enum TextAnimationType {
  none,
  fade,
  slideUp,
  slideDown,
  slideLeft,
  slideRight,
  pop,
  typewriter,
  scale,
  bounce,
}

enum AnimationEasing { linear, easeIn, easeOut, easeInOut }

/// One in- or out-animation. A zero [duration] or [TextAnimationType.none]
/// means no animation.
class TextAnimation {
  TextAnimation({
    this.type = TextAnimationType.none,
    this.duration = Duration.zero,
    this.easing = AnimationEasing.easeOut,
    this.slideDistancePx = 80,
  }) {
    if (duration.isNegative) {
      throw ArgumentError.value(duration, 'duration', 'must be >= 0');
    }
    checkNonNegative('slideDistancePx', slideDistancePx);
  }

  factory TextAnimation.fromJson(Map<String, Object?> json) {
    T lookup<T extends Enum>(List<T> values, String? name, T fallback) {
      for (final value in values) {
        if (value.name == name) {
          return value;
        }
      }
      if (name == null) {
        return fallback;
      }
      throw FormatException('unknown animation value: $name');
    }

    return TextAnimation(
      type: lookup(
        TextAnimationType.values,
        json['type'] as String?,
        TextAnimationType.none,
      ),
      duration: Duration(
        milliseconds: (json['durationMs'] as num?)?.toInt() ?? 0,
      ),
      easing: lookup(
        AnimationEasing.values,
        json['easing'] as String?,
        AnimationEasing.easeOut,
      ),
      slideDistancePx: (json['slideDistancePx'] as num?)?.toDouble() ?? 80,
    );
  }

  static final TextAnimation none = TextAnimation();

  final TextAnimationType type;
  final Duration duration;
  final AnimationEasing easing;

  /// Travel distance for slide animations, in pixels on a 1080px-tall
  /// reference canvas (preview/export scale it by canvas height).
  final double slideDistancePx;

  bool get isActive =>
      type != TextAnimationType.none && duration > Duration.zero;

  bool get isSlide =>
      type == TextAnimationType.slideUp ||
      type == TextAnimationType.slideDown ||
      type == TextAnimationType.slideLeft ||
      type == TextAnimationType.slideRight;

  Map<String, Object?> toJson() => {
        'type': type.name,
        'durationMs': duration.inMilliseconds,
        'easing': easing.name,
        'slideDistancePx': slideDistancePx,
      };

  @override
  bool operator ==(Object other) =>
      other is TextAnimation &&
      other.type == type &&
      other.duration == duration &&
      other.easing == easing &&
      other.slideDistancePx == slideDistancePx;

  @override
  int get hashCode => Object.hash(type, duration, easing, slideDistancePx);

  @override
  String toString() =>
      'TextAnimation(${type.name}, ${duration.inMilliseconds}ms)';
}
