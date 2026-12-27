/// The free-form text overlay layer model.
library;

import 'animation.dart';
import 'model.dart';

const Object _unset = Object();

TextLoopAnimation _loopFromJson(Object? name) {
  if (name == null) return TextLoopAnimation.none;
  for (final loop in TextLoopAnimation.values) {
    if (loop.name == name) return loop;
  }
  throw FormatException('unknown loop animation: $name');
}

/// A timed text overlay: content (any script, incl. Gurmukhi/Punjabi),
/// font reference, size, colour, stroke/shadow/glow/background, alignment,
/// normalised position, and in/out animation parameters.
///
/// Position is the anchor point as a fraction of the canvas
/// ([positionX]/[positionY] in 0..1); how the text box hangs off the
/// anchor follows [alignment] horizontally and centres vertically.
/// Times are [start] inclusive, [end] exclusive.
class TextLayer {
  TextLayer({
    required String id,
    required this.content,
    required this.start,
    required this.end,
    FontRef? font,
    this.fontSizePx = 48,
    this.color = TextColor.white,
    this.stroke,
    this.shadow,
    this.glow,
    this.background,
    this.alignment = TextAlignment.center,
    this.positionX = 0.5,
    this.positionY = 0.5,
    this.opacity = 1.0,
    this.rotationDeg = 0,
    this.lineSpacingPx = 0,
    this.letterSpacingPx = 0,
    TextAnimation? animationIn,
    TextAnimation? animationOut,
    this.loopAnimation = TextLoopAnimation.none,
    this.loopPeriod = const Duration(milliseconds: 1600),
  })  : id = checkId('id', id),
        font = font ?? FontRef(family: 'Noto Sans'),
        animationIn = animationIn ?? TextAnimation.none,
        animationOut = animationOut ?? TextAnimation.none {
    if (content.trim().isEmpty) {
      throw ArgumentError.value(content, 'content', 'must not be empty');
    }
    checkTimeRange('text layer', start, end);
    checkPositive('fontSizePx', fontSizePx);
    checkRange('positionX', positionX, 0, 1);
    checkRange('positionY', positionY, 0, 1);
    checkRange('opacity', opacity, 0, 1);
    if (!rotationDeg.isFinite) {
      throw ArgumentError.value(rotationDeg, 'rotationDeg', 'must be finite');
    }
    if (!lineSpacingPx.isFinite || !letterSpacingPx.isFinite) {
      throw ArgumentError('line/letter spacing must be finite');
    }
    if (loopPeriod <= Duration.zero) {
      throw ArgumentError.value(loopPeriod, 'loopPeriod', 'must be > 0');
    }
    final animTotal = this.animationIn.duration + this.animationOut.duration;
    if (animTotal > duration) {
      throw ArgumentError(
        'animation in+out (${animTotal.inMilliseconds}ms) exceeds layer '
        'duration (${duration.inMilliseconds}ms)',
      );
    }
  }

  factory TextLayer.fromJson(Map<String, Object?> json) {
    Map<String, Object?>? mapOrNull(Object? value) =>
        value == null ? null : (value as Map).cast<String, Object?>();
    final strokeJson = mapOrNull(json['stroke']);
    final shadowJson = mapOrNull(json['shadow']);
    final glowJson = mapOrNull(json['glow']);
    final backgroundJson = mapOrNull(json['background']);
    final fontJson = mapOrNull(json['font']);
    final inJson = mapOrNull(json['animationIn']);
    final outJson = mapOrNull(json['animationOut']);
    final alignmentName = json['alignment'] as String? ?? 'center';
    final alignment = TextAlignment.values.where(
      (a) => a.name == alignmentName,
    );
    if (alignment.isEmpty) {
      throw FormatException('unknown alignment: $alignmentName');
    }
    return TextLayer(
      id: json['id'] as String? ?? '',
      content: json['content'] as String? ?? '',
      start: Duration(milliseconds: (json['startMs'] as num?)?.toInt() ?? 0),
      end: Duration(milliseconds: (json['endMs'] as num?)?.toInt() ?? 0),
      font: fontJson == null ? null : FontRef.fromJson(fontJson),
      fontSizePx: (json['fontSizePx'] as num?)?.toDouble() ?? 48,
      color: TextColor.parse(json['color'] as String? ?? '#FFFFFFFF'),
      stroke: strokeJson == null ? null : TextStroke.fromJson(strokeJson),
      shadow: shadowJson == null ? null : TextShadow.fromJson(shadowJson),
      glow: glowJson == null ? null : TextGlow.fromJson(glowJson),
      background: backgroundJson == null
          ? null
          : TextBackground.fromJson(backgroundJson),
      alignment: alignment.first,
      positionX: (json['positionX'] as num?)?.toDouble() ?? 0.5,
      positionY: (json['positionY'] as num?)?.toDouble() ?? 0.5,
      opacity: (json['opacity'] as num?)?.toDouble() ?? 1.0,
      rotationDeg: (json['rotationDeg'] as num?)?.toDouble() ?? 0,
      lineSpacingPx: (json['lineSpacingPx'] as num?)?.toDouble() ?? 0,
      letterSpacingPx: (json['letterSpacingPx'] as num?)?.toDouble() ?? 0,
      animationIn: inJson == null ? null : TextAnimation.fromJson(inJson),
      animationOut: outJson == null ? null : TextAnimation.fromJson(outJson),
      loopAnimation: _loopFromJson(json['loopAnimation']),
      loopPeriod: Duration(
        milliseconds: (json['loopPeriodMs'] as num?)?.toInt() ?? 1600,
      ),
    );
  }

  final String id;

  /// The text itself; may contain newlines and any Unicode script.
  final String content;
  final Duration start;

  /// Exclusive end time.
  final Duration end;
  final FontRef font;

  /// Font size in output pixels (at export resolution).
  final double fontSizePx;
  final TextColor color;
  final TextStroke? stroke;
  final TextShadow? shadow;
  final TextGlow? glow;
  final TextBackground? background;
  final TextAlignment alignment;

  /// Anchor position as a fraction of canvas width/height, 0..1.
  final double positionX;
  final double positionY;

  /// Layer opacity 0..1, multiplied with the colour alpha.
  final double opacity;

  /// Clockwise rotation in degrees (preview-layer; FFmpeg builder warns).
  final double rotationDeg;
  final double lineSpacingPx;
  final double letterSpacingPx;
  final TextAnimation animationIn;
  final TextAnimation animationOut;
  final TextLoopAnimation loopAnimation;
  final Duration loopPeriod;

  /// In/out/loop as one set (shared preview/export evaluator).
  TextAnimationSet get animationSet => TextAnimationSet(
        animationIn: animationIn,
        animationOut: animationOut,
        loop: loopAnimation,
        loopPeriod: loopPeriod,
      );

  Duration get duration => end - start;

  List<String> get lines => content.split('\n');
  bool get isMultiline => content.contains('\n');

  bool isActiveAt(Duration time) => time >= start && time < end;

  /// 0.0 at [start] .. 1.0 at [end]; clamped outside the layer's span.
  double progressAt(Duration time) {
    if (time <= start) {
      return 0;
    }
    if (time >= end) {
      return 1;
    }
    return (time - start).inMicroseconds / duration.inMicroseconds;
  }

  TextLayer copyWith({
    String? content,
    Duration? start,
    Duration? end,
    FontRef? font,
    double? fontSizePx,
    TextColor? color,
    Object? stroke = _unset,
    Object? shadow = _unset,
    Object? glow = _unset,
    Object? background = _unset,
    TextAlignment? alignment,
    double? positionX,
    double? positionY,
    double? opacity,
    double? rotationDeg,
    double? lineSpacingPx,
    double? letterSpacingPx,
    TextAnimation? animationIn,
    TextAnimation? animationOut,
    TextLoopAnimation? loopAnimation,
    Duration? loopPeriod,
  }) {
    return TextLayer(
      id: id,
      content: content ?? this.content,
      start: start ?? this.start,
      end: end ?? this.end,
      font: font ?? this.font,
      fontSizePx: fontSizePx ?? this.fontSizePx,
      color: color ?? this.color,
      stroke: identical(stroke, _unset) ? this.stroke : stroke as TextStroke?,
      shadow: identical(shadow, _unset) ? this.shadow : shadow as TextShadow?,
      glow: identical(glow, _unset) ? this.glow : glow as TextGlow?,
      background: identical(background, _unset)
          ? this.background
          : background as TextBackground?,
      alignment: alignment ?? this.alignment,
      positionX: positionX ?? this.positionX,
      positionY: positionY ?? this.positionY,
      opacity: opacity ?? this.opacity,
      rotationDeg: rotationDeg ?? this.rotationDeg,
      lineSpacingPx: lineSpacingPx ?? this.lineSpacingPx,
      letterSpacingPx: letterSpacingPx ?? this.letterSpacingPx,
      animationIn: animationIn ?? this.animationIn,
      animationOut: animationOut ?? this.animationOut,
      loopAnimation: loopAnimation ?? this.loopAnimation,
      loopPeriod: loopPeriod ?? this.loopPeriod,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'content': content,
        'startMs': start.inMilliseconds,
        'endMs': end.inMilliseconds,
        'font': font.toJson(),
        'fontSizePx': fontSizePx,
        'color': color.toJson(),
        if (stroke != null) 'stroke': stroke!.toJson(),
        if (shadow != null) 'shadow': shadow!.toJson(),
        if (glow != null) 'glow': glow!.toJson(),
        if (background != null) 'background': background!.toJson(),
        'alignment': alignment.name,
        'positionX': positionX,
        'positionY': positionY,
        'opacity': opacity,
        'rotationDeg': rotationDeg,
        'lineSpacingPx': lineSpacingPx,
        'letterSpacingPx': letterSpacingPx,
        'animationIn': animationIn.toJson(),
        'animationOut': animationOut.toJson(),
        'loopAnimation': loopAnimation.name,
        'loopPeriodMs': loopPeriod.inMilliseconds,
      };

  @override
  bool operator ==(Object other) =>
      other is TextLayer &&
      other.id == id &&
      other.content == content &&
      other.start == start &&
      other.end == end &&
      other.font == font &&
      other.fontSizePx == fontSizePx &&
      other.color == color &&
      other.stroke == stroke &&
      other.shadow == shadow &&
      other.glow == glow &&
      other.background == background &&
      other.alignment == alignment &&
      other.positionX == positionX &&
      other.positionY == positionY &&
      other.opacity == opacity &&
      other.rotationDeg == rotationDeg &&
      other.lineSpacingPx == lineSpacingPx &&
      other.letterSpacingPx == letterSpacingPx &&
      other.animationIn == animationIn &&
      other.animationOut == animationOut &&
      other.loopAnimation == loopAnimation &&
      other.loopPeriod == loopPeriod;

  @override
  int get hashCode => Object.hashAll([
        id,
        content,
        start,
        end,
        font,
        fontSizePx,
        color,
        stroke,
        shadow,
        glow,
        background,
        alignment,
        positionX,
        positionY,
        opacity,
        rotationDeg,
        lineSpacingPx,
        letterSpacingPx,
        animationIn,
        animationOut,
        loopAnimation,
        loopPeriod,
      ]);

  @override
  String toString() => 'TextLayer($id, "$content", $start..$end)';
}
