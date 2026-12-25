/// S13 picture-in-picture transform -> FFmpeg scale/rotate/overlay
/// filtergraph fragment.
///
/// Position/size are normalised to the canvas: [PipTransform.x]/[y] is
/// the top-left corner, [PipTransform.widthFraction] the PiP width as a
/// fraction of canvas width. Height follows the source aspect unless
/// [PipTransform.heightFraction] is set (stretch). Corner radius is
/// implemented with the same rounded-rect `geq` alpha as masks.
/// Approximation: rotation expands the PiP bounding box (`rotw`/`roth`)
/// and the overlay position is the unrotated top-left, so a rotated PiP
/// pivots around its centre-ish box, not exactly the editor anchor.
/// Parity NOT RUN.
library;

import 'dart:math' as math;

import 'common.dart';
import 'mask.dart';

enum PipCorner { topLeft, topRight, bottomLeft, bottomRight, centre }

class PipTransform {
  PipTransform({
    double x = 0.65,
    double y = 0.65,
    double widthFraction = 0.3,
    double? heightFraction,
    double rotationDegrees = 0,
    double opacity = 1,
    double cornerRadiusFraction = 0,
    this.flipHorizontal = false,
    this.flipVertical = false,
  })  : x = checkRange(x, -1, 1, 'x'),
        y = checkRange(y, -1, 1, 'y'),
        widthFraction = checkRange(widthFraction, 0.01, 2, 'widthFraction'),
        heightFraction = heightFraction == null
            ? null
            : checkRange(heightFraction, 0.01, 2, 'heightFraction'),
        rotationDegrees =
            checkRange(rotationDegrees, -360, 360, 'rotationDegrees'),
        opacity = checkRange(opacity, 0, 1, 'opacity'),
        cornerRadiusFraction =
            checkRange(cornerRadiusFraction, 0, 0.5, 'cornerRadiusFraction');

  /// Places the PiP in a canvas corner with [margin] (normalised) and
  /// the given size; height defaults to 16:9-of-width for placement
  /// maths when [heightFraction] is omitted — pass it explicitly for
  /// exact bottom/centre placement of non-16:9 sources.
  factory PipTransform.inCorner(
    PipCorner corner, {
    double widthFraction = 0.3,
    double? heightFraction,
    double margin = 0.03,
    double opacity = 1,
    double cornerRadiusFraction = 0,
  }) {
    checkRange(margin, 0, 0.5, 'margin');
    final height = heightFraction ?? widthFraction * 9 / 16;
    final (x, y) = switch (corner) {
      PipCorner.topLeft => (margin, margin),
      PipCorner.topRight => (1 - margin - widthFraction, margin),
      PipCorner.bottomLeft => (margin, 1 - margin - height),
      PipCorner.bottomRight => (
          1 - margin - widthFraction,
          1 - margin - height
        ),
      PipCorner.centre => ((1 - widthFraction) / 2, (1 - height) / 2),
    };
    return PipTransform(
      x: x,
      y: y,
      widthFraction: widthFraction,
      heightFraction: heightFraction,
      opacity: opacity,
      cornerRadiusFraction: cornerRadiusFraction,
    );
  }

  factory PipTransform.fromJson(Map<String, Object?> json) {
    final height = json['heightFraction'];
    if (height != null && height is! num) {
      throw const FormatException('heightFraction must be a number');
    }
    bool flag(String key) {
      final value = json[key];
      if (value != null && value is! bool) {
        throw FormatException('$key must be a bool');
      }
      return value as bool? ?? false;
    }

    return PipTransform(
      x: jsonDouble(json, 'x', -1, 1, fallback: 0.65),
      y: jsonDouble(json, 'y', -1, 1, fallback: 0.65),
      widthFraction: jsonDouble(json, 'widthFraction', 0.01, 2, fallback: 0.3),
      heightFraction: (height as num?)?.toDouble(),
      rotationDegrees:
          jsonDouble(json, 'rotationDegrees', -360, 360, fallback: 0),
      opacity: jsonDouble(json, 'opacity', 0, 1, fallback: 1),
      cornerRadiusFraction:
          jsonDouble(json, 'cornerRadiusFraction', 0, 0.5, fallback: 0),
      flipHorizontal: flag('flipHorizontal'),
      flipVertical: flag('flipVertical'),
    );
  }

  /// Top-left corner, normalised to canvas (may go off-canvas).
  final double x;
  final double y;
  final double widthFraction;

  /// Null = preserve source aspect.
  final double? heightFraction;
  final double rotationDegrees;
  final double opacity;

  /// Corner radius as a fraction of the PiP width, 0..0.5.
  final double cornerRadiusFraction;
  final bool flipHorizontal;
  final bool flipVertical;

  Map<String, Object?> toJson() => {
        'x': x,
        'y': y,
        'widthFraction': widthFraction,
        if (heightFraction != null) 'heightFraction': heightFraction,
        'rotationDegrees': rotationDegrees,
        'opacity': opacity,
        'cornerRadiusFraction': cornerRadiusFraction,
        'flipHorizontal': flipHorizontal,
        'flipVertical': flipVertical,
      };

  static int _even(double value) {
    final rounded = value.round();
    return math.max(2, rounded.isEven ? rounded : rounded + 1);
  }

  /// Filtergraph fragment: scales/transforms [foregroundLabel] and
  /// overlays it on [backgroundLabel] at canvas [canvasWidth]x
  /// [canvasHeight], producing [outputLabel].
  String toFfmpegGraph({
    required String backgroundLabel,
    required String foregroundLabel,
    required String outputLabel,
    required int canvasWidth,
    required int canvasHeight,
  }) {
    if (canvasWidth <= 0 || canvasHeight <= 0) {
      throw ArgumentError(
        'canvas size must be positive, got ${canvasWidth}x$canvasHeight',
      );
    }
    final pipWidth = _even(canvasWidth * widthFraction);
    final pipHeight = heightFraction == null
        ? -2 // keep aspect, even height
        : _even(canvasHeight * heightFraction!);
    final overlayX = (x * canvasWidth).round();
    final overlayY = (y * canvasHeight).round();

    final steps = <String>['scale=$pipWidth:$pipHeight'];
    if (flipHorizontal) steps.add('hflip');
    if (flipVertical) steps.add('vflip');
    if (cornerRadiusFraction > 0 || opacity < 1) {
      steps.add('format=rgba');
    }
    if (cornerRadiusFraction > 0) {
      // Rounded-rect alpha over the PiP box itself. Height fraction is
      // unknown pre-scale when preserving aspect, so the mask uses the
      // geq frame's own W/H via normalised coordinates: width 1,
      // height 1, radius relative to width. RectMask cornerRadius is
      // capped at half the smaller side; clamp honestly.
      final mask = RectMask(
        centreX: 0.5,
        centreY: 0.5,
        width: 1,
        height: 1,
        cornerRadius: math.min(cornerRadiusFraction, 0.5),
        feather: 0.002,
      );
      steps.add(mask.toFfmpegGeqFilter(includeFormat: false));
    }
    if (opacity < 1) {
      steps.add('colorchannelmixer=aa=${fmtNum(opacity)}');
    }
    if (rotationDegrees != 0) {
      final radians = rotationDegrees * math.pi / 180;
      steps.add('format=rgba');
      steps.add(
        'rotate=${fmtNum(radians)}'
        ':ow=rotw(${fmtNum(radians)}):oh=roth(${fmtNum(radians)}):c=none',
      );
    }

    return '[$foregroundLabel]${steps.join(',')}[pipfg];'
        '[$backgroundLabel][pipfg]'
        'overlay=x=$overlayX:y=$overlayY:format=auto'
        '[$outputLabel]';
  }

  @override
  bool operator ==(Object other) =>
      other is PipTransform &&
      other.x == x &&
      other.y == y &&
      other.widthFraction == widthFraction &&
      other.heightFraction == heightFraction &&
      other.rotationDegrees == rotationDegrees &&
      other.opacity == opacity &&
      other.cornerRadiusFraction == cornerRadiusFraction &&
      other.flipHorizontal == flipHorizontal &&
      other.flipVertical == flipVertical;

  @override
  int get hashCode => Object.hash(
        x,
        y,
        widthFraction,
        heightFraction,
        rotationDegrees,
        opacity,
        cornerRadiusFraction,
        flipHorizontal,
        flipVertical,
      );
}
