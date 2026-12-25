/// Beauty parameter model (S15).
///
/// Every strength is an integer in `0..100` as shown in the UI
/// (0 = off / original, 100 = maximum). The shader layer consumes the
/// normalised `0.0..1.0` form via [BeautySettings.normalised]; see
/// `shader_uniforms.dart`. This file is pure model: no detection, no GPU.
library;

/// UI grouping for a [BeautyParameter].
enum BeautyCategory {
  skin,
  faceReshape,
  bodyReshape,
  makeup,
  hair,
  portraitLight,
}

/// One adjustable beauty effect. Declaration order is the intended UI
/// order within each category.
enum BeautyParameter {
  // --- Skin / retouch -------------------------------------------------
  skinSmooth(BeautyCategory.skin, 'Skin smooth'),
  blemishRemoval(BeautyCategory.skin, 'Blemish removal'),
  darkCircleReduction(BeautyCategory.skin, 'Dark circles'),
  teethWhitening(BeautyCategory.skin, 'Whiten teeth'),
  eyeBrightening(BeautyCategory.skin, 'Brighten eyes'),

  // --- Face reshape ---------------------------------------------------
  faceSlim(BeautyCategory.faceReshape, 'Slim face'),
  jawReshape(BeautyCategory.faceReshape, 'Jaw'),
  cheekReshape(BeautyCategory.faceReshape, 'Cheeks'),
  foreheadReshape(BeautyCategory.faceReshape, 'Forehead'),
  chinReshape(BeautyCategory.faceReshape, 'Chin'),
  noseReshape(BeautyCategory.faceReshape, 'Nose'),
  lipReshape(BeautyCategory.faceReshape, 'Lips'),
  eyeReshape(BeautyCategory.faceReshape, 'Eyes'),

  // --- Body reshape ---------------------------------------------------
  bodySlim(BeautyCategory.bodyReshape, 'Slim body'),
  waistReshape(BeautyCategory.bodyReshape, 'Waist'),
  shoulderReshape(BeautyCategory.bodyReshape, 'Shoulders'),
  hipReshape(BeautyCategory.bodyReshape, 'Hips'),
  legLengthen(BeautyCategory.bodyReshape, 'Leg length'),
  headSize(BeautyCategory.bodyReshape, 'Head size'),

  // --- Makeup ---------------------------------------------------------
  lipstick(BeautyCategory.makeup, 'Lipstick'),
  blush(BeautyCategory.makeup, 'Blush'),
  eyeshadow(BeautyCategory.makeup, 'Eyeshadow'),
  eyeliner(BeautyCategory.makeup, 'Eyeliner'),
  brows(BeautyCategory.makeup, 'Brows'),
  lashes(BeautyCategory.makeup, 'Lashes'),
  contactLenses(BeautyCategory.makeup, 'Lenses'),

  // --- Hair -----------------------------------------------------------
  hairColour(BeautyCategory.hair, 'Hair colour'),

  // --- Portrait light -------------------------------------------------
  portraitLight(BeautyCategory.portraitLight, 'Portrait light');

  const BeautyParameter(this.category, this.label);

  final BeautyCategory category;
  final String label;

  /// Stable serialisation key (the enum name; never rename casually).
  String get key => name;

  static BeautyParameter? fromKey(String key) {
    for (final p in BeautyParameter.values) {
      if (p.name == key) return p;
    }
    return null;
  }

  static List<BeautyParameter> inCategory(BeautyCategory category) =>
      BeautyParameter.values.where((p) => p.category == category).toList();
}

/// An RGBA colour with 8-bit channels, chosen for makeup/hair/lenses.
class RgbaColor {
  const RgbaColor(this.r, this.g, this.b, [this.a = 255])
      : assert(r >= 0 && r <= 255),
        assert(g >= 0 && g <= 255),
        assert(b >= 0 && b <= 255),
        assert(a >= 0 && a <= 255);

  factory RgbaColor.fromHex(String hex) {
    var s = hex.trim();
    if (s.startsWith('#')) s = s.substring(1);
    if (s.length == 6) s = 'FF$s';
    if (s.length != 8) {
      throw FormatException('expected #RRGGBB or #AARRGGBB', hex);
    }
    final v = int.parse(s, radix: 16);
    return RgbaColor(
        (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF, (v >> 24) & 0xFF);
  }

  factory RgbaColor.fromJson(Map<String, Object?> json) => RgbaColor(
        (json['r']! as num).toInt(),
        (json['g']! as num).toInt(),
        (json['b']! as num).toInt(),
        ((json['a'] as num?) ?? 255).toInt(),
      );

  final int r;
  final int g;
  final int b;
  final int a;

  /// Normalised `[r, g, b, a]` in `0.0..1.0`, shader-ready.
  List<double> get normalised =>
      <double>[r / 255.0, g / 255.0, b / 255.0, a / 255.0];

  String get hex => '#${r.toRadixString(16).padLeft(2, '0')}'
          '${g.toRadixString(16).padLeft(2, '0')}'
          '${b.toRadixString(16).padLeft(2, '0')}'
      .toUpperCase();

  Map<String, Object?> toJson() =>
      <String, Object?>{'r': r, 'g': g, 'b': b, 'a': a};

  @override
  bool operator ==(Object other) =>
      other is RgbaColor &&
      r == other.r &&
      g == other.g &&
      b == other.b &&
      a == other.a;

  @override
  int get hashCode => Object.hash(r, g, b, a);

  @override
  String toString() => 'RgbaColor($hex, a=$a)';
}

/// Which colour slot a makeup/hair choice belongs to.
enum BeautyColourSlot {
  lipstick,
  blush,
  eyeshadow,
  eyeliner,
  brows,
  lenses,
  hair,
}

/// Style choices that accompany a strength (strength 0 disables them).
enum PortraitLightStyle { softbox, window, goldenHour, studioRing, neonGlow }

enum BlushStyle { apples, swept, sunKissed }

enum LensStyle { natural, hazelRing, greyMist, honey }

/// Immutable set of beauty strengths plus colour/style choices.
///
/// Strengths default to 0 (original). Values outside `0..100` are
/// rejected with [ArgumentError] rather than silently clamped, so UI or
/// import bugs surface instead of producing a different look.
class BeautySettings {
  BeautySettings({
    Map<BeautyParameter, int> strengths = const <BeautyParameter, int>{},
    Map<BeautyColourSlot, RgbaColor> colours =
        const <BeautyColourSlot, RgbaColor>{},
    this.portraitLightStyle = PortraitLightStyle.softbox,
    this.blushStyle = BlushStyle.apples,
    this.lensStyle = LensStyle.natural,
  })  : strengths = Map<BeautyParameter, int>.unmodifiable(strengths),
        colours = Map<BeautyColourSlot, RgbaColor>.unmodifiable(colours) {
    for (final entry in this.strengths.entries) {
      checkStrength(entry.key, entry.value);
    }
  }

  factory BeautySettings.fromJson(Map<String, Object?> json) {
    final strengths = <BeautyParameter, int>{};
    final rawStrengths =
        (json['strengths'] as Map<String, Object?>?) ?? const {};
    rawStrengths.forEach((key, value) {
      final param = BeautyParameter.fromKey(key);
      // Unknown keys are ignored for forward compatibility with newer
      // project files; known keys are validated by the constructor.
      if (param != null) strengths[param] = (value! as num).toInt();
    });
    final colours = <BeautyColourSlot, RgbaColor>{};
    final rawColours = (json['colours'] as Map<String, Object?>?) ?? const {};
    rawColours.forEach((key, value) {
      for (final slot in BeautyColourSlot.values) {
        if (slot.name == key) {
          colours[slot] = RgbaColor.fromJson(value! as Map<String, Object?>);
        }
      }
    });
    T style<T extends Enum>(List<T> values, Object? name, T fallback) {
      for (final v in values) {
        if (v.name == name) return v;
      }
      return fallback;
    }

    return BeautySettings(
      strengths: strengths,
      colours: colours,
      portraitLightStyle: style(PortraitLightStyle.values,
          json['portraitLightStyle'], PortraitLightStyle.softbox),
      blushStyle:
          style(BlushStyle.values, json['blushStyle'], BlushStyle.apples),
      lensStyle: style(LensStyle.values, json['lensStyle'], LensStyle.natural),
    );
  }

  static const int minStrength = 0;
  static const int maxStrength = 100;

  static void checkStrength(BeautyParameter param, int value) {
    if (value < minStrength || value > maxStrength) {
      throw ArgumentError.value(
          value, param.name, 'strength must be $minStrength..$maxStrength');
    }
  }

  /// The untouched original: every strength 0.
  static final BeautySettings identity = BeautySettings();

  final Map<BeautyParameter, int> strengths;
  final Map<BeautyColourSlot, RgbaColor> colours;
  final PortraitLightStyle portraitLightStyle;
  final BlushStyle blushStyle;
  final LensStyle lensStyle;

  int strengthOf(BeautyParameter param) => strengths[param] ?? 0;

  /// Shader-ready strength in `0.0..1.0`.
  double normalised(BeautyParameter param) => strengthOf(param) / 100.0;

  bool get isIdentity =>
      BeautyParameter.values.every((p) => strengthOf(p) == 0);

  /// Parameters currently doing something, in UI order.
  List<BeautyParameter> get activeParameters => BeautyParameter.values
      .where((p) => strengthOf(p) > 0)
      .toList(growable: false);

  RgbaColor? colourOf(BeautyColourSlot slot) => colours[slot];

  BeautySettings withStrength(BeautyParameter param, int value) {
    checkStrength(param, value);
    final next = Map<BeautyParameter, int>.of(strengths);
    if (value == 0) {
      next.remove(param);
    } else {
      next[param] = value;
    }
    return _copy(strengths: next);
  }

  BeautySettings withColour(BeautyColourSlot slot, RgbaColor colour) {
    final next = Map<BeautyColourSlot, RgbaColor>.of(colours)..[slot] = colour;
    return _copy(colours: next);
  }

  BeautySettings withStyles({
    PortraitLightStyle? portraitLightStyle,
    BlushStyle? blushStyle,
    LensStyle? lensStyle,
  }) =>
      _copy(
        portraitLightStyle: portraitLightStyle,
        blushStyle: blushStyle,
        lensStyle: lensStyle,
      );

  BeautySettings _copy({
    Map<BeautyParameter, int>? strengths,
    Map<BeautyColourSlot, RgbaColor>? colours,
    PortraitLightStyle? portraitLightStyle,
    BlushStyle? blushStyle,
    LensStyle? lensStyle,
  }) =>
      BeautySettings(
        strengths: strengths ?? this.strengths,
        colours: colours ?? this.colours,
        portraitLightStyle: portraitLightStyle ?? this.portraitLightStyle,
        blushStyle: blushStyle ?? this.blushStyle,
        lensStyle: lensStyle ?? this.lensStyle,
      );

  /// Blend toward [other] by [t] in `0.0..1.0` (strengths rounded).
  /// Used for preset transitions and before/after scrubbing. Colours and
  /// styles switch at the midpoint.
  BeautySettings lerp(BeautySettings other, double t) {
    if (t.isNaN || t < 0 || t > 1) {
      throw ArgumentError.value(t, 't', 'must be 0.0..1.0');
    }
    final next = <BeautyParameter, int>{};
    for (final p in BeautyParameter.values) {
      final v =
          (strengthOf(p) + (other.strengthOf(p) - strengthOf(p)) * t).round();
      if (v != 0) next[p] = v;
    }
    final useOther = t >= 0.5;
    return BeautySettings(
      strengths: next,
      colours: useOther ? other.colours : colours,
      portraitLightStyle:
          useOther ? other.portraitLightStyle : portraitLightStyle,
      blushStyle: useOther ? other.blushStyle : blushStyle,
      lensStyle: useOther ? other.lensStyle : lensStyle,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'strengths': <String, Object?>{
          for (final e in strengths.entries) e.key.name: e.value,
        },
        'colours': <String, Object?>{
          for (final e in colours.entries) e.key.name: e.value.toJson(),
        },
        'portraitLightStyle': portraitLightStyle.name,
        'blushStyle': blushStyle.name,
        'lensStyle': lensStyle.name,
      };

  @override
  bool operator ==(Object other) {
    if (other is! BeautySettings) return false;
    if (portraitLightStyle != other.portraitLightStyle ||
        blushStyle != other.blushStyle ||
        lensStyle != other.lensStyle ||
        strengths.length != other.strengths.length ||
        colours.length != other.colours.length) {
      return false;
    }
    for (final p in BeautyParameter.values) {
      if (strengthOf(p) != other.strengthOf(p)) return false;
    }
    for (final s in BeautyColourSlot.values) {
      if (colourOf(s) != other.colourOf(s)) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        Object.hashAll(BeautyParameter.values.map(strengthOf)),
        Object.hashAll(BeautyColourSlot.values.map(colourOf)),
        portraitLightStyle,
        blushStyle,
        lensStyle,
      );

  @override
  String toString() => 'BeautySettings($strengths)';
}
