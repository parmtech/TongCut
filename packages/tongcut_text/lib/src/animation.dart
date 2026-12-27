/// Text in/out/loop animations + lyrics-style caption highlight.
///
/// One set of formulas drives both surfaces (preview = export):
/// [evaluateTextAnimation] is what the preview overlay applies at the
/// playhead (opacity / offset / scale / typewriter reveal), and
/// [buildTextAnimFfmpeg] emits FFmpeg `drawtext` expressions
/// (`alpha=`, `x=`/`y=` offsets, `fontsize=` scale) implementing the
/// identical math over absolute time `t`, plus
/// [typewriterSegments] for the stepped reveal/erase. All presets
/// are TongCut's own; no third-party animation assets.
///
/// Slide distance is authored in pixels on a 1080px-tall reference
/// canvas and scaled by the real canvas height on both surfaces, so
/// a 720p export and the phone preview move the text by the same
/// fraction of the frame.
library;

import 'dart:math' as math;

import 'model.dart';

/// Reference canvas height slide distances / bounce amplitude are
/// authored against.
const double textAnimReferenceHeightPx = 1080;

/// Bounce hop amplitude as a fraction of canvas height.
const double textAnimBounceAmplitudeFraction = 0.06;

/// Loop animation kinds, repeating for the whole clip.
enum TextLoopAnimation {
  none,

  /// Gentle scale breathing (±8%).
  pulse,

  /// Repeated small hops.
  bounce,

  /// Opacity breathing (1.0 → 0.5 → 1.0).
  fade,

  /// Horizontal sway.
  slide,
}

/// A clip's full animation: one in, one out, one loop.
class TextAnimationSet {
  TextAnimationSet({
    TextAnimation? animationIn,
    TextAnimation? animationOut,
    this.loop = TextLoopAnimation.none,
    this.loopPeriod = const Duration(milliseconds: 1600),
  })  : animationIn = animationIn ?? TextAnimation.none,
        animationOut = animationOut ?? TextAnimation.none {
    if (loopPeriod <= Duration.zero) {
      throw ArgumentError.value(loopPeriod, 'loopPeriod', 'must be > 0');
    }
  }

  factory TextAnimationSet.fromJson(Map<String, Object?> json) {
    Map<String, Object?>? mapOrNull(Object? value, String field) {
      if (value == null) return null;
      if (value is! Map) {
        throw FormatException('text animation $field must be an object');
      }
      return value.cast<String, Object?>();
    }

    final loopName = json['loop'];
    final loop = TextLoopAnimation.values.where((l) => l.name == loopName);
    if (loopName != null && loop.isEmpty) {
      throw FormatException('unknown loop animation: $loopName');
    }
    final periodMs = json['loopPeriodMs'];
    if (periodMs != null && periodMs is! num) {
      throw const FormatException('loopPeriodMs must be a number');
    }
    final inJson = mapOrNull(json['in'], 'in');
    final outJson = mapOrNull(json['out'], 'out');
    return TextAnimationSet(
      animationIn: inJson == null ? null : TextAnimation.fromJson(inJson),
      animationOut: outJson == null ? null : TextAnimation.fromJson(outJson),
      loop: loop.isEmpty ? TextLoopAnimation.none : loop.first,
      loopPeriod: Duration(milliseconds: (periodMs as num?)?.toInt() ?? 1600),
    );
  }

  static final TextAnimationSet none = TextAnimationSet();

  final TextAnimation animationIn;
  final TextAnimation animationOut;
  final TextLoopAnimation loop;
  final Duration loopPeriod;

  bool get isActive =>
      animationIn.isActive ||
      animationOut.isActive ||
      loop != TextLoopAnimation.none;

  bool get hasTypewriter =>
      (animationIn.isActive &&
          animationIn.type == TextAnimationType.typewriter) ||
      (animationOut.isActive &&
          animationOut.type == TextAnimationType.typewriter);

  TextAnimationSet copyWith({
    TextAnimation? animationIn,
    TextAnimation? animationOut,
    TextLoopAnimation? loop,
    Duration? loopPeriod,
  }) =>
      TextAnimationSet(
        animationIn: animationIn ?? this.animationIn,
        animationOut: animationOut ?? this.animationOut,
        loop: loop ?? this.loop,
        loopPeriod: loopPeriod ?? this.loopPeriod,
      );

  Map<String, Object?> toJson() => {
        'in': animationIn.toJson(),
        'out': animationOut.toJson(),
        'loop': loop.name,
        'loopPeriodMs': loopPeriod.inMilliseconds,
      };

  @override
  bool operator ==(Object other) =>
      other is TextAnimationSet &&
      other.animationIn == animationIn &&
      other.animationOut == animationOut &&
      other.loop == loop &&
      other.loopPeriod == loopPeriod;

  @override
  int get hashCode => Object.hash(animationIn, animationOut, loop, loopPeriod);

  @override
  String toString() => 'TextAnimationSet(in: ${animationIn.type.name}, '
      'out: ${animationOut.type.name}, loop: ${loop.name})';
}

/// One of TongCut's own named animation presets.
class TextAnimationPreset {
  const TextAnimationPreset({
    required this.id,
    required this.name,
    required this.description,
    required this.set,
  });

  final String id;
  final String name;
  final String description;
  final TextAnimationSet set;
}

TextAnimation _anim(
  TextAnimationType type,
  int ms, [
  AnimationEasing easing = AnimationEasing.easeOut,
]) =>
    TextAnimation(
      type: type,
      duration: Duration(milliseconds: ms),
      easing: easing,
    );

/// Own preset catalogue shown in the Text sheet. Durations are the
/// preset defaults; the sheet's duration control overrides in/out.
final List<TextAnimationPreset> textAnimationPresets = [
  TextAnimationPreset(
    id: 'none',
    name: 'None',
    description: 'Text appears and disappears with the clip.',
    set: TextAnimationSet.none,
  ),
  TextAnimationPreset(
    id: 'lemon-fade',
    name: 'Lemon Fade',
    description: 'Fade in, fade out.',
    set: TextAnimationSet(
      animationIn: _anim(TextAnimationType.fade, 500),
      animationOut: _anim(TextAnimationType.fade, 500),
    ),
  ),
  TextAnimationPreset(
    id: 'rise',
    name: 'Rise',
    description: 'Slides up in, slides down out.',
    set: TextAnimationSet(
      animationIn: _anim(TextAnimationType.slideUp, 600),
      animationOut: _anim(TextAnimationType.slideDown, 500),
    ),
  ),
  TextAnimationPreset(
    id: 'pop-scale',
    name: 'Pop Scale',
    description: 'Scales up in, scales down out.',
    set: TextAnimationSet(
      animationIn: _anim(TextAnimationType.scale, 450),
      animationOut: _anim(TextAnimationType.scale, 400),
    ),
  ),
  TextAnimationPreset(
    id: 'typewriter',
    name: 'Typewriter',
    description: 'Reveals character by character, then fades out.',
    set: TextAnimationSet(
      animationIn: _anim(
        TextAnimationType.typewriter,
        1200,
        AnimationEasing.linear,
      ),
      animationOut: _anim(TextAnimationType.fade, 400),
    ),
  ),
  TextAnimationPreset(
    id: 'bounce-in',
    name: 'Bounce',
    description: 'Hops in with a decaying bounce, fades out.',
    set: TextAnimationSet(
      animationIn: _anim(TextAnimationType.bounce, 800),
      animationOut: _anim(TextAnimationType.fade, 400),
    ),
  ),
  TextAnimationPreset(
    id: 'gentle-pulse',
    name: 'Gentle Pulse',
    description: 'Fades in, then breathes in a loop.',
    set: TextAnimationSet(
      animationIn: _anim(TextAnimationType.fade, 500),
      animationOut: _anim(TextAnimationType.fade, 500),
      loop: TextLoopAnimation.pulse,
    ),
  ),
  TextAnimationPreset(
    id: 'lyric-bounce',
    name: 'Lyric Bounce',
    description: 'Bounces in and keeps a small hop loop.',
    set: TextAnimationSet(
      animationIn: _anim(TextAnimationType.bounce, 700),
      animationOut: _anim(TextAnimationType.fade, 400),
      loop: TextLoopAnimation.bounce,
      loopPeriod: const Duration(milliseconds: 900),
    ),
  ),
];

/// The preset with [id], or null.
TextAnimationPreset? textAnimationPresetById(String id) {
  for (final preset in textAnimationPresets) {
    if (preset.id == id) return preset;
  }
  return null;
}

/// In/out durations clamped so in + out never exceeds the clip:
/// both scale down proportionally. Preview, export expressions and
/// typewriter segments all use these effective durations.
({Duration inDur, Duration outDur}) effectiveAnimDurations(
  TextAnimationSet set,
  Duration clipDuration,
) {
  var inDur =
      set.animationIn.isActive ? set.animationIn.duration : Duration.zero;
  var outDur =
      set.animationOut.isActive ? set.animationOut.duration : Duration.zero;
  final total = inDur + outDur;
  if (total > clipDuration && total > Duration.zero) {
    final factor = clipDuration.inMicroseconds / total.inMicroseconds;
    inDur = Duration(microseconds: (inDur.inMicroseconds * factor).floor());
    outDur = clipDuration - inDur;
  }
  return (inDur: inDur, outDur: outDur);
}

double _easedValue(double p, AnimationEasing easing) {
  final x = p.clamp(0.0, 1.0).toDouble();
  return switch (easing) {
    AnimationEasing.linear => x,
    AnimationEasing.easeIn => x * x,
    AnimationEasing.easeOut => 1 - (1 - x) * (1 - x),
    AnimationEasing.easeInOut =>
      x < 0.5 ? 2 * x * x : 1 - math.pow(-2 * x + 2, 2) / 2,
  };
}

/// What the animation does to the text at one instant.
class TextAnimFrame {
  const TextAnimFrame({
    this.opacity = 1,
    this.offsetXFraction = 0,
    this.offsetYFraction = 0,
    this.scale = 1,
    this.visibleClusters,
  });

  /// Multiplier on the text colour alpha, 0..1.
  final double opacity;

  /// Offset as a fraction of canvas height (both axes, so preview
  /// and export agree at any aspect ratio).
  final double offsetXFraction;
  final double offsetYFraction;

  /// Font-size multiplier (preview scales the widget, export scales
  /// drawtext fontsize by the same factor).
  final double scale;

  /// Grapheme clusters visible under a typewriter animation, or
  /// null when the whole text shows.
  final int? visibleClusters;

  static const TextAnimFrame identity = TextAnimFrame();
}

/// Splits [text] into user-perceived clusters well enough for a
/// typewriter reveal: base rune + combining marks / Indic vowel
/// signs / virama-joined consonants / ZWJ sequences / variation
/// selectors / emoji modifiers stay together, so Gurmukhi and
/// Devanagari conjuncts are never torn apart mid-reveal.
List<String> splitTextClusters(String text) {
  bool isCombining(int r) =>
      (r >= 0x0300 && r <= 0x036F) || // combining diacriticals
      (r >= 0x0900 && r <= 0x097F && _indicMark(r)) ||
      (r >= 0x0A01 && r <= 0x0A75 && _gurmukhiMark(r)) ||
      (r >= 0x1AB0 && r <= 0x1AFF) ||
      (r >= 0x1DC0 && r <= 0x1DFF) ||
      (r >= 0x20D0 && r <= 0x20FF) ||
      (r >= 0xFE00 && r <= 0xFE0F) || // variation selectors
      (r >= 0xFE20 && r <= 0xFE2F) ||
      (r >= 0x1F3FB && r <= 0x1F3FF); // emoji skin tones
  bool isVirama(int r) => r == 0x094D || r == 0x0A4D; // Devanagari/Gurmukhi
  const zwj = 0x200D;
  final clusters = <String>[];
  final runes = text.runes.toList();
  var i = 0;
  while (i < runes.length) {
    final start = i;
    i++;
    // Absorb combining marks, virama+next consonant chains and ZWJ.
    while (i < runes.length) {
      final r = runes[i];
      if (isCombining(r)) {
        i++;
        if (isVirama(r) && i < runes.length) i++; // joined consonant
        continue;
      }
      if (r == zwj && i + 1 < runes.length) {
        i += 2;
        continue;
      }
      break;
    }
    clusters.add(String.fromCharCodes(runes.sublist(start, i)));
  }
  return clusters;
}

bool _indicMark(int r) =>
    (r >= 0x0900 && r <= 0x0902) ||
    r == 0x093A ||
    r == 0x093C ||
    (r >= 0x093E && r <= 0x094F) ||
    (r >= 0x0951 && r <= 0x0957) ||
    (r >= 0x0962 && r <= 0x0963) ||
    r == 0x0981;

bool _gurmukhiMark(int r) =>
    (r >= 0x0A01 && r <= 0x0A03) ||
    r == 0x0A3C ||
    (r >= 0x0A3E && r <= 0x0A4D) ||
    (r >= 0x0A51 && r <= 0x0A51) ||
    (r >= 0x0A70 && r <= 0x0A71) ||
    r == 0x0A75;

/// The first [count] clusters of [text] (typewriter reveal text).
String textClusterPrefix(String text, int count) {
  final clusters = splitTextClusters(text);
  if (count >= clusters.length) return text;
  if (count <= 0) return '';
  return clusters.take(count).join();
}

/// Evaluates [set] at [localTime] inside a clip of [clipDuration].
/// This is the preview math; [buildTextAnimFfmpeg] is the same math
/// as FFmpeg expressions.
TextAnimFrame evaluateTextAnimation(
  TextAnimationSet set, {
  required Duration clipDuration,
  required Duration localTime,
  required String text,
}) {
  if (!set.isActive || clipDuration <= Duration.zero) {
    return TextAnimFrame.identity;
  }
  final local = localTime < Duration.zero
      ? Duration.zero
      : (localTime > clipDuration ? clipDuration : localTime);
  final (:inDur, :outDur) = effectiveAnimDurations(set, clipDuration);
  var opacity = 1.0;
  var offsetX = 0.0;
  var offsetY = 0.0;
  var scale = 1.0;
  int? visible;

  void apply(TextAnimation anim, Duration dur, {required bool isIn}) {
    if (!anim.isActive || dur <= Duration.zero) return;
    // p: 0 at the far end of the window, 1 fully arrived (in) or
    // fully remaining (out).
    final double p;
    if (isIn) {
      if (local >= dur) return;
      p = local.inMicroseconds / dur.inMicroseconds;
    } else {
      final remaining = clipDuration - local;
      if (remaining >= dur) return;
      p = remaining.inMicroseconds / dur.inMicroseconds;
    }
    final eased = _easedValue(p, anim.easing);
    final slideFraction = anim.slideDistancePx / textAnimReferenceHeightPx;
    switch (anim.type) {
      case TextAnimationType.none:
        break;
      case TextAnimationType.fade:
        opacity *= eased;
      case TextAnimationType.slideUp:
        offsetY += (isIn ? 1 : -1) * (1 - eased) * slideFraction;
      case TextAnimationType.slideDown:
        offsetY += (isIn ? -1 : 1) * (1 - eased) * slideFraction;
      case TextAnimationType.slideLeft:
        offsetX += (isIn ? 1 : -1) * (1 - eased) * slideFraction;
      case TextAnimationType.slideRight:
        offsetX += (isIn ? -1 : 1) * (1 - eased) * slideFraction;
      case TextAnimationType.pop:
      case TextAnimationType.scale:
        scale *= 0.2 + 0.8 * eased;
      case TextAnimationType.bounce:
        // Decaying hops: amplitude shrinks to zero as the window
        // completes (in) or as the clip ends (out, mirrored).
        final progress = isIn ? p : 1 - p;
        final decay = isIn ? 1 - p : p;
        offsetY -= textAnimBounceAmplitudeFraction *
            decay *
            math.sin(3 * math.pi * progress).abs();
        scale *= 0.9 + 0.1 * eased;
      case TextAnimationType.typewriter:
        // Stepped reveal is linear in time and quantized to the
        // same steps export emits as drawtext segments, so preview
        // and export show the identical prefix at any instant.
        final clusters = splitTextClusters(text).length;
        final steps = math.min(clusters, maxTypewriterSteps);
        final step = steps == 0 ? 0 : (p * steps).ceil().clamp(0, steps);
        final shown = steps == 0
            ? 0
            : (step * clusters / steps).ceil().clamp(0, clusters);
        visible = visible == null ? shown : math.min(visible!, shown);
    }
  }

  apply(set.animationIn, inDur, isIn: true);
  apply(set.animationOut, outDur, isIn: false);

  if (set.loop != TextLoopAnimation.none) {
    final phase = (local.inMicroseconds / set.loopPeriod.inMicroseconds) % 1.0;
    switch (set.loop) {
      case TextLoopAnimation.none:
        break;
      case TextLoopAnimation.pulse:
        scale *= 1 + 0.08 * math.sin(2 * math.pi * phase);
      case TextLoopAnimation.bounce:
        offsetY -= 0.03 * math.sin(math.pi * phase).abs();
      case TextLoopAnimation.fade:
        opacity *= 0.75 + 0.25 * math.cos(2 * math.pi * phase);
      case TextLoopAnimation.slide:
        offsetX += 0.02 * math.sin(2 * math.pi * phase);
    }
  }

  return TextAnimFrame(
    opacity: opacity.clamp(0.0, 1.0).toDouble(),
    offsetXFraction: offsetX,
    offsetYFraction: offsetY,
    scale: scale,
    visibleClusters: visible,
  );
}

/// One stepped typewriter segment: [text] shows during
/// `[start, end)` (absolute timeline/export time).
class TypewriterSegment {
  const TypewriterSegment({
    required this.start,
    required this.end,
    required this.text,
  });

  final Duration start;
  final Duration end;
  final String text;
}

/// Maximum drawtext segments a typewriter reveal is stepped into;
/// longer texts reveal several clusters per step. The preview
/// evaluator quantizes to the identical steps.
const int maxTypewriterSteps = 60;

/// Stepped reveal/erase segments for a typewriter in/out, or null
/// when [set] has no typewriter. The middle full-text span is one
/// segment. Empty-prefix spans are omitted (nothing to draw).
List<TypewriterSegment>? typewriterSegments(
  TextAnimationSet set, {
  required String text,
  required Duration clipStart,
  required Duration clipDuration,
}) {
  if (!set.hasTypewriter) return null;
  final clusters = splitTextClusters(text);
  if (clusters.isEmpty) return const [];
  final (:inDur, :outDur) = effectiveAnimDurations(set, clipDuration);
  final steps = math.min(clusters.length, maxTypewriterSteps);
  int clustersAtStep(int step) =>
      (step * clusters.length / steps).ceil().clamp(0, clusters.length);
  final segments = <TypewriterSegment>[];
  var cursor = clipStart;
  final inTypewriter = set.animationIn.isActive &&
      set.animationIn.type == TextAnimationType.typewriter &&
      inDur > Duration.zero;
  final outTypewriter = set.animationOut.isActive &&
      set.animationOut.type == TextAnimationType.typewriter &&
      outDur > Duration.zero;
  if (inTypewriter) {
    for (var step = 1; step <= steps; step++) {
      final segStart = clipStart +
          Duration(
            microseconds: (inDur.inMicroseconds * (step - 1) / steps).round(),
          );
      final segEnd = step == steps
          ? clipStart + inDur
          : clipStart +
              Duration(
                microseconds: (inDur.inMicroseconds * step / steps).round(),
              );
      final prefix = clusters.take(clustersAtStep(step)).join();
      if (prefix.isNotEmpty && segEnd > segStart) {
        segments.add(
          TypewriterSegment(start: segStart, end: segEnd, text: prefix),
        );
      }
    }
    cursor = clipStart + inDur;
  }
  final outStart = clipStart + clipDuration - outDur;
  final fullEnd = outTypewriter ? outStart : clipStart + clipDuration;
  if (fullEnd > cursor) {
    segments.add(TypewriterSegment(start: cursor, end: fullEnd, text: text));
  }
  if (outTypewriter) {
    // Segment k covers remaining-fraction ((steps-k-1)/steps,
    // (steps-k)/steps], matching the evaluator's ceil(p*steps).
    for (var k = 0; k < steps; k++) {
      final segStart = outStart +
          Duration(microseconds: (outDur.inMicroseconds * k / steps).round());
      final segEnd = k == steps - 1
          ? clipStart + clipDuration
          : outStart +
              Duration(
                microseconds: (outDur.inMicroseconds * (k + 1) / steps).round(),
              );
      final prefix = clusters.take(clustersAtStep(steps - k)).join();
      if (prefix.isNotEmpty && segEnd > segStart) {
        segments.add(
          TypewriterSegment(start: segStart, end: segEnd, text: prefix),
        );
      }
    }
  }
  return segments;
}

/// FFmpeg drawtext expressions implementing [evaluateTextAnimation].
class TextAnimFfmpeg {
  const TextAnimFfmpeg({
    required this.alphaExpr,
    required this.xOffsetExpr,
    required this.yOffsetExpr,
    required this.scaleExpr,
  });

  /// `alpha=` expression (1 when no fade/loop-fade).
  final String alphaExpr;

  /// Pixel offsets to add to the drawtext `x=`/`y=` anchor.
  final String xOffsetExpr;
  final String yOffsetExpr;

  /// Font-size multiplier; `fontsize='base*(scaleExpr)'`.
  final String scaleExpr;

  bool get isIdentity =>
      alphaExpr == '1' &&
      xOffsetExpr == '0' &&
      yOffsetExpr == '0' &&
      scaleExpr == '1';
}

String _fmt(double value) {
  var text = value.toStringAsFixed(6);
  if (text.contains('.')) {
    text = text.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
  return text == '-0' ? '0' : text;
}

String _easedExpr(String p, AnimationEasing easing) => switch (easing) {
      AnimationEasing.linear => '($p)',
      AnimationEasing.easeIn => 'pow($p,2)',
      AnimationEasing.easeOut => '(1-pow(1-($p),2))',
      AnimationEasing.easeInOut =>
        'if(lt($p,0.5),2*pow($p,2),1-pow(-2*($p)+2,2)/2)',
    };

/// Builds the drawtext expressions for [set] on a clip spanning
/// `[clipStart, clipStart + clipDuration)` of a [canvasHeightPx]-tall
/// canvas. Typewriter reveal is not an expression — use
/// [typewriterSegments] for the stepped text; every other kind is
/// represented here exactly as the preview evaluates it.
TextAnimFfmpeg buildTextAnimFfmpeg(
  TextAnimationSet set, {
  required Duration clipStart,
  required Duration clipDuration,
  required double canvasHeightPx,
}) {
  const identity = TextAnimFfmpeg(
    alphaExpr: '1',
    xOffsetExpr: '0',
    yOffsetExpr: '0',
    scaleExpr: '1',
  );
  if (!set.isActive || clipDuration <= Duration.zero) return identity;
  final startS = clipStart.inMicroseconds / 1000000.0;
  final endS = startS + clipDuration.inMicroseconds / 1000000.0;
  final (:inDur, :outDur) = effectiveAnimDurations(set, clipDuration);
  final alphaFactors = <String>[];
  final xTerms = <String>[];
  final yTerms = <String>[];
  final scaleFactors = <String>[];
  final heightScale = canvasHeightPx / textAnimReferenceHeightPx;

  void apply(TextAnimation anim, Duration dur, {required bool isIn}) {
    if (!anim.isActive || dur <= Duration.zero) return;
    final durS = dur.inMicroseconds / 1000000.0;
    // p mirrors the evaluator: in → (t-start)/dur, out → (end-t)/dur,
    // clipped to 0..1 so expressions are safe outside the window
    // (drawtext enable= already gates the clip range).
    final p = isIn
        ? 'clip((t-${_fmt(startS)})/${_fmt(durS)},0,1)'
        : 'clip((${_fmt(endS)}-t)/${_fmt(durS)},0,1)';
    final eased = _easedExpr(p, anim.easing);
    final slidePx = anim.slideDistancePx * heightScale;
    switch (anim.type) {
      case TextAnimationType.none:
      case TextAnimationType.typewriter:
        break; // stepped segments, not an expression
      case TextAnimationType.fade:
        alphaFactors.add(eased);
      case TextAnimationType.slideUp:
        yTerms.add('${isIn ? '' : '-'}((1-$eased)*${_fmt(slidePx)})');
      case TextAnimationType.slideDown:
        yTerms.add('${isIn ? '-' : ''}((1-$eased)*${_fmt(slidePx)})');
      case TextAnimationType.slideLeft:
        xTerms.add('${isIn ? '' : '-'}((1-$eased)*${_fmt(slidePx)})');
      case TextAnimationType.slideRight:
        xTerms.add('${isIn ? '-' : ''}((1-$eased)*${_fmt(slidePx)})');
      case TextAnimationType.pop:
      case TextAnimationType.scale:
        scaleFactors.add('(0.2+0.8*$eased)');
      case TextAnimationType.bounce:
        final ampPx = textAnimBounceAmplitudeFraction * canvasHeightPx;
        // progress/decay mirror the evaluator exactly.
        final progress = isIn ? p : '(1-$p)';
        final decay = isIn ? '(1-$p)' : p;
        yTerms.add('(-${_fmt(ampPx)}*$decay*abs(sin(3*PI*$progress)))');
        scaleFactors.add('(0.9+0.1*$eased)');
    }
  }

  apply(set.animationIn, inDur, isIn: true);
  apply(set.animationOut, outDur, isIn: false);

  if (set.loop != TextLoopAnimation.none) {
    final periodS = set.loopPeriod.inMicroseconds / 1000000.0;
    final phase = '((t-${_fmt(startS)})/${_fmt(periodS)})';
    switch (set.loop) {
      case TextLoopAnimation.none:
        break;
      case TextLoopAnimation.pulse:
        scaleFactors.add('(1+0.08*sin(2*PI*$phase))');
      case TextLoopAnimation.bounce:
        yTerms.add('(-${_fmt(0.03 * canvasHeightPx)}*abs(sin(PI*$phase)))');
      case TextLoopAnimation.fade:
        alphaFactors.add('(0.75+0.25*cos(2*PI*$phase))');
      case TextLoopAnimation.slide:
        xTerms.add('(${_fmt(0.02 * canvasHeightPx)}*sin(2*PI*$phase))');
    }
  }

  String product(List<String> factors) =>
      factors.isEmpty ? '1' : factors.join('*');
  String sum(List<String> terms) => terms.isEmpty ? '0' : terms.join('+');
  return TextAnimFfmpeg(
    alphaExpr: product(alphaFactors),
    xOffsetExpr: sum(xTerms),
    yOffsetExpr: sum(yTerms),
    scaleExpr: product(scaleFactors),
  );
}

// --- Lyrics-style caption highlight -----------------------------------

/// Lyrics mode over manual captions (auto captions are AI and
/// skipped; this only restyles captions the user typed/imported):
/// the current line is highlighted, neighbouring lines dimmed.
class LyricsSettings {
  LyricsSettings({
    this.enabled = false,
    this.highlightColor = TextColor.matteLemon,
    this.dimOpacity = 0.45,
    this.showNeighbours = true,
  }) {
    checkRange('dimOpacity', dimOpacity, 0, 1);
  }

  factory LyricsSettings.fromJson(Map<String, Object?> json) {
    final enabled = json['enabled'];
    if (enabled != null && enabled is! bool) {
      throw const FormatException('lyrics enabled must be a bool');
    }
    final neighbours = json['showNeighbours'];
    if (neighbours != null && neighbours is! bool) {
      throw const FormatException('lyrics showNeighbours must be a bool');
    }
    final dim = json['dimOpacity'];
    if (dim != null && dim is! num) {
      throw const FormatException('lyrics dimOpacity must be a number');
    }
    final color = json['highlightColor'];
    if (color != null && color is! String) {
      throw const FormatException('lyrics highlightColor must be a string');
    }
    try {
      return LyricsSettings(
        enabled: enabled as bool? ?? false,
        highlightColor: color == null
            ? TextColor.matteLemon
            : TextColor.parse(color as String),
        dimOpacity: (dim as num?)?.toDouble() ?? 0.45,
        showNeighbours: neighbours as bool? ?? true,
      );
    } on ArgumentError catch (e) {
      throw FormatException('invalid lyrics settings: ${e.message}');
    }
  }

  final bool enabled;

  /// Colour of the current (sung) line. Matte Lemon on carbon by
  /// default (brand rule: never on white).
  final TextColor highlightColor;

  /// Opacity of previous/next lines, 0..1.
  final double dimOpacity;

  /// Show previous/next caption lines around the current one.
  final bool showNeighbours;

  LyricsSettings copyWith({
    bool? enabled,
    TextColor? highlightColor,
    double? dimOpacity,
    bool? showNeighbours,
  }) =>
      LyricsSettings(
        enabled: enabled ?? this.enabled,
        highlightColor: highlightColor ?? this.highlightColor,
        dimOpacity: dimOpacity ?? this.dimOpacity,
        showNeighbours: showNeighbours ?? this.showNeighbours,
      );

  Map<String, Object?> toJson() => {
        'enabled': enabled,
        'highlightColor': highlightColor.toJson(),
        'dimOpacity': dimOpacity,
        'showNeighbours': showNeighbours,
      };

  @override
  bool operator ==(Object other) =>
      other is LyricsSettings &&
      other.enabled == enabled &&
      other.highlightColor == highlightColor &&
      other.dimOpacity == dimOpacity &&
      other.showNeighbours == showNeighbours;

  @override
  int get hashCode =>
      Object.hash(enabled, highlightColor, dimOpacity, showNeighbours);
}

enum LyricsLineRole { previous, current, next }

/// One rendered lyrics line at an instant.
class LyricsLine {
  const LyricsLine({
    required this.text,
    required this.role,
    required this.highlighted,
  });

  final String text;
  final LyricsLineRole role;

  /// True for the line being sung at this instant.
  final bool highlighted;
}

/// Which line of a multi-line cue is highlighted at [localTime]:
/// the cue duration is split evenly across its lines (manual
/// timing — no audio analysis, no AI).
int lyricsHighlightIndex({
  required int lineCount,
  required Duration clipDuration,
  required Duration localTime,
}) {
  if (lineCount <= 1 || clipDuration <= Duration.zero) return 0;
  final fraction = (localTime.inMicroseconds / clipDuration.inMicroseconds)
      .clamp(0.0, 0.999999);
  return (fraction * lineCount).floor().clamp(0, lineCount - 1);
}

/// The lyrics lines to render for the caption clip active now.
///
/// Single-line cue: previous / current (highlighted) / next caption
/// lines (neighbours omitted when [LyricsSettings.showNeighbours]
/// is off or absent). Multi-line cue: its own lines, highlighted
/// line advancing evenly across the cue (line-by-line timing).
/// Preview and export both call this, so they highlight identically.
List<LyricsLine> lyricsLinesFor({
  required LyricsSettings settings,
  required String currentText,
  String? previousText,
  String? nextText,
  required Duration clipDuration,
  required Duration localTime,
}) {
  final currentLines = currentText
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  if (currentLines.length > 1) {
    final highlighted = lyricsHighlightIndex(
      lineCount: currentLines.length,
      clipDuration: clipDuration,
      localTime: localTime,
    );
    return [
      for (var i = 0; i < currentLines.length; i++)
        LyricsLine(
          text: currentLines[i],
          role: i < highlighted
              ? LyricsLineRole.previous
              : i > highlighted
                  ? LyricsLineRole.next
                  : LyricsLineRole.current,
          highlighted: i == highlighted,
        ),
    ];
  }
  String? singleLine(String? text) {
    if (text == null) return null;
    final lines = text
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    return lines.isEmpty ? null : lines.last;
  }

  String? nextSingleLine(String? text) {
    if (text == null) return null;
    final lines = text
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    return lines.isEmpty ? null : lines.first;
  }

  final previous = settings.showNeighbours ? singleLine(previousText) : null;
  final next = settings.showNeighbours ? nextSingleLine(nextText) : null;
  return [
    if (previous != null)
      LyricsLine(
        text: previous,
        role: LyricsLineRole.previous,
        highlighted: false,
      ),
    LyricsLine(
      text: currentLines.isEmpty ? currentText.trim() : currentLines.single,
      role: LyricsLineRole.current,
      highlighted: true,
    ),
    if (next != null)
      LyricsLine(text: next, role: LyricsLineRole.next, highlighted: false),
  ];
}
