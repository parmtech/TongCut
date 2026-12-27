import 'json_helpers.dart';

/// Named canvas aspect-ratio presets offered by the editor.
///
/// [original] means "match the first video clip's source dimensions";
/// the resolved pixel size is still stored on [CanvasSettings] so export
/// never has to guess. [custom] is any user-entered size.
enum CanvasRatio {
  /// 9:16 vertical (shorts/reels-style), 1080x1920.
  vertical9x16,

  /// 16:9 horizontal, 1920x1080.
  horizontal16x9,

  /// 1:1 square, 1080x1080.
  square1x1,

  /// 4:5 portrait, 1080x1350.
  portrait4x5,

  /// Match the source media dimensions.
  original,

  /// Arbitrary user-entered dimensions.
  custom,
}

/// What fills the canvas where the (cropped/rotated/zoomed) base
/// clip does not cover it.
enum CanvasBackgroundKind {
  /// Solid [CanvasSettings.backgroundColorArgb].
  colour,

  /// The base clip itself, cover-scaled to the canvas and Gaussian
  /// blurred (`gblur`, LGPL) — the classic blurred-fill look. The
  /// blur source is the same cropped/flipped/rotated frame the
  /// foreground shows, so preview and export agree.
  blur,

  /// A user-picked still image, cover-scaled/cropped to the canvas.
  /// The path is stored like a LUT path: export refuses honestly
  /// when the file is missing instead of substituting a colour.
  image,
}

/// Frame/border drawn over the finished canvas frame (topmost, so
/// it borders overlays and text too — the same drawbox the export
/// planner applies after compositing).
enum CanvasFrameStyle {
  /// No frame (also when the width is 0).
  none,

  /// One solid border of [CanvasSettings.frameWidthFraction].
  solid,

  /// Outer border plus a thinner inner border inset by one width.
  double,
}

/// Immutable output-canvas settings for a project.
///
/// Width/height are the export pixel size at the "1080p-class" baseline;
/// the render/export layers scale from these, they do not redefine them.
///
/// Canvas depth (burn-down slice 1): beyond the ratio, the canvas
/// carries a base-clip transform — crop insets, quarter-turn + fine
/// rotation, flips, zoom/pan — a background (colour / blurred fill /
/// image) and a frame border. Every field is JSON-round-tripped with
/// defaults, so projects saved before this slice load unchanged
/// (identity transform, black colour background, no frame). The
/// transform applies to base video clips in the shared render graph
/// (preview = export); overlay/text/sticker layers keep canvas
/// coordinates, and the frame borders the composited result.
class CanvasSettings {
  /// Creates canvas settings. Both dimensions must be positive and
  /// every transform/background/frame value must be in range —
  /// invalid combinations throw [ArgumentError] here so a corrupt
  /// project fails at load, never mid-export.
  CanvasSettings({
    required this.width,
    required this.height,
    this.ratio = CanvasRatio.custom,
    this.backgroundColorArgb = 0xFF000000,
    this.cropLeft = 0,
    this.cropTop = 0,
    this.cropRight = 0,
    this.cropBottom = 0,
    this.rotationQuarterTurns = 0,
    this.rotationDegrees = 0,
    this.flipHorizontal = false,
    this.flipVertical = false,
    this.zoom = 1,
    this.panX = 0,
    this.panY = 0,
    this.backgroundKind = CanvasBackgroundKind.colour,
    this.backgroundBlurSigma = 24,
    this.backgroundImagePath,
    this.backgroundDim = 0,
    this.frameStyle = CanvasFrameStyle.none,
    this.frameWidthFraction = 0,
    this.frameColorArgb = 0xFFFFFFFF,
  }) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError(
        'Canvas dimensions must be positive, got ${width}x$height',
      );
    }
    void range(String field, double value, double min, double max) {
      if (value.isNaN || value.isInfinite || value < min || value > max) {
        throw ArgumentError(
          'Canvas $field must be in [$min, $max], got $value',
        );
      }
    }

    range('cropLeft', cropLeft, 0, 0.9);
    range('cropTop', cropTop, 0, 0.9);
    range('cropRight', cropRight, 0, 0.9);
    range('cropBottom', cropBottom, 0, 0.9);
    if (cropLeft + cropRight >= 0.95 || cropTop + cropBottom >= 0.95) {
      throw ArgumentError(
        'Canvas crop insets leave less than 5% of the frame: '
        'left=$cropLeft right=$cropRight top=$cropTop bottom=$cropBottom',
      );
    }
    if (rotationQuarterTurns < 0 || rotationQuarterTurns > 3) {
      throw ArgumentError(
        'Canvas rotationQuarterTurns must be in [0, 3], '
        'got $rotationQuarterTurns',
      );
    }
    range('rotationDegrees', rotationDegrees, -45, 45);
    range('zoom', zoom, 0.25, 4);
    range('panX', panX, -1, 1);
    range('panY', panY, -1, 1);
    range('backgroundBlurSigma', backgroundBlurSigma, 1, 100);
    range('backgroundDim', backgroundDim, 0, 0.9);
    range('frameWidthFraction', frameWidthFraction, 0, 0.1);
    if (backgroundKind == CanvasBackgroundKind.image &&
        (backgroundImagePath == null || backgroundImagePath!.isEmpty)) {
      throw ArgumentError(
        'Canvas backgroundKind=image needs a backgroundImagePath',
      );
    }
  }

  /// 9:16 vertical, 1080x1920.
  factory CanvasSettings.vertical9x16() => CanvasSettings(
        width: 1080,
        height: 1920,
        ratio: CanvasRatio.vertical9x16,
      );

  /// 16:9 horizontal, 1920x1080.
  factory CanvasSettings.horizontal16x9() => CanvasSettings(
        width: 1920,
        height: 1080,
        ratio: CanvasRatio.horizontal16x9,
      );

  /// 1:1 square, 1080x1080.
  factory CanvasSettings.square1x1() => CanvasSettings(
        width: 1080,
        height: 1080,
        ratio: CanvasRatio.square1x1,
      );

  /// 4:5 portrait, 1080x1350.
  factory CanvasSettings.portrait4x5() => CanvasSettings(
        width: 1080,
        height: 1350,
        ratio: CanvasRatio.portrait4x5,
      );

  /// Canvas matching a source clip's pixel dimensions.
  factory CanvasSettings.original(int sourceWidth, int sourceHeight) =>
      CanvasSettings(
        width: sourceWidth,
        height: sourceHeight,
        ratio: CanvasRatio.original,
      );

  /// Arbitrary dimensions.
  factory CanvasSettings.custom(int width, int height) =>
      CanvasSettings(width: width, height: height);

  /// Output width in pixels.
  final int width;

  /// Output height in pixels.
  final int height;

  /// Which preset (if any) produced these dimensions.
  final CanvasRatio ratio;

  /// ARGB colour shown where no clip covers the canvas (colour
  /// background, and the reveal colour behind masks/chroma).
  final int backgroundColorArgb;

  /// Crop insets as fractions of the source frame (0 = no crop on
  /// that side). Applied before flip/rotate/fit, in source space.
  final double cropLeft;
  final double cropTop;
  final double cropRight;
  final double cropBottom;

  /// Clockwise quarter turns (0–3), applied after crop/flip.
  final int rotationQuarterTurns;

  /// Fine clockwise rotation in degrees (-45..45) after the
  /// quarter turns; corners reveal the background.
  final double rotationDegrees;

  /// Mirror the cropped frame horizontally / vertically.
  final bool flipHorizontal;
  final bool flipVertical;

  /// Foreground scale relative to fit-to-canvas (1 = fit, >1 zooms
  /// in and crops at the canvas edge, <1 shrinks over background).
  final double zoom;

  /// Foreground centre offset as fractions of canvas width/height.
  final double panX;
  final double panY;

  /// Background fill kind; see [CanvasBackgroundKind].
  final CanvasBackgroundKind backgroundKind;

  /// `gblur` sigma for [CanvasBackgroundKind.blur] at canvas size;
  /// the compiler scales it with the render target.
  final double backgroundBlurSigma;

  /// Still-image path for [CanvasBackgroundKind.image].
  final String? backgroundImagePath;

  /// Darkening of a blur/image background, 0..0.9 (0 = as-is).
  final double backgroundDim;

  /// Frame border style; see [CanvasFrameStyle].
  final CanvasFrameStyle frameStyle;

  /// Border thickness as a fraction of the canvas short side.
  final double frameWidthFraction;

  /// ARGB frame border colour.
  final int frameColorArgb;

  /// Width / height.
  double get aspectRatio => width / height;

  /// True when taller than wide.
  bool get isPortrait => height > width;

  /// True when wider than tall.
  bool get isLandscape => width > height;

  /// True when width equals height.
  bool get isSquare => width == height;

  /// Cropped frame width as a fraction of the source width.
  double get cropWidthFraction => 1 - cropLeft - cropRight;

  /// Cropped frame height as a fraction of the source height.
  double get cropHeightFraction => 1 - cropTop - cropBottom;

  /// True when crop/flip/rotate/zoom/pan change nothing.
  bool get transformIsIdentity =>
      cropLeft == 0 &&
      cropTop == 0 &&
      cropRight == 0 &&
      cropBottom == 0 &&
      rotationQuarterTurns == 0 &&
      rotationDegrees == 0 &&
      !flipHorizontal &&
      !flipVertical &&
      zoom == 1 &&
      panX == 0 &&
      panY == 0;

  /// True when a frame border is actually drawn.
  bool get hasFrame =>
      frameStyle != CanvasFrameStyle.none && frameWidthFraction > 0;

  /// True when the whole canvas depth state is the pre-slice
  /// default (identity transform, colour background, no frame) —
  /// the only state a decoder texture can show as-is.
  bool get isPlain =>
      transformIsIdentity &&
      backgroundKind == CanvasBackgroundKind.colour &&
      !hasFrame;

  /// Returns a copy with the given fields replaced.
  /// [clearBackgroundImagePath] drops the image path (switching the
  /// background kind away from image in the same copy).
  CanvasSettings copyWith({
    int? width,
    int? height,
    CanvasRatio? ratio,
    int? backgroundColorArgb,
    double? cropLeft,
    double? cropTop,
    double? cropRight,
    double? cropBottom,
    int? rotationQuarterTurns,
    double? rotationDegrees,
    bool? flipHorizontal,
    bool? flipVertical,
    double? zoom,
    double? panX,
    double? panY,
    CanvasBackgroundKind? backgroundKind,
    double? backgroundBlurSigma,
    String? backgroundImagePath,
    bool clearBackgroundImagePath = false,
    double? backgroundDim,
    CanvasFrameStyle? frameStyle,
    double? frameWidthFraction,
    int? frameColorArgb,
  }) {
    return CanvasSettings(
      width: width ?? this.width,
      height: height ?? this.height,
      ratio: ratio ?? this.ratio,
      backgroundColorArgb: backgroundColorArgb ?? this.backgroundColorArgb,
      cropLeft: cropLeft ?? this.cropLeft,
      cropTop: cropTop ?? this.cropTop,
      cropRight: cropRight ?? this.cropRight,
      cropBottom: cropBottom ?? this.cropBottom,
      rotationQuarterTurns: rotationQuarterTurns ?? this.rotationQuarterTurns,
      rotationDegrees: rotationDegrees ?? this.rotationDegrees,
      flipHorizontal: flipHorizontal ?? this.flipHorizontal,
      flipVertical: flipVertical ?? this.flipVertical,
      zoom: zoom ?? this.zoom,
      panX: panX ?? this.panX,
      panY: panY ?? this.panY,
      backgroundKind: backgroundKind ?? this.backgroundKind,
      backgroundBlurSigma: backgroundBlurSigma ?? this.backgroundBlurSigma,
      backgroundImagePath: clearBackgroundImagePath
          ? null
          : (backgroundImagePath ?? this.backgroundImagePath),
      backgroundDim: backgroundDim ?? this.backgroundDim,
      frameStyle: frameStyle ?? this.frameStyle,
      frameWidthFraction: frameWidthFraction ?? this.frameWidthFraction,
      frameColorArgb: frameColorArgb ?? this.frameColorArgb,
    );
  }

  /// Serializes to the `.tongcut` JSON shape. Depth fields are
  /// always written; readers default them, so older files load and
  /// newer files stay readable field-by-field.
  Map<String, Object?> toJson() => {
        'width': width,
        'height': height,
        'ratio': ratio.name,
        'backgroundColorArgb': backgroundColorArgb,
        'cropLeft': cropLeft,
        'cropTop': cropTop,
        'cropRight': cropRight,
        'cropBottom': cropBottom,
        'rotationQuarterTurns': rotationQuarterTurns,
        'rotationDegrees': rotationDegrees,
        'flipHorizontal': flipHorizontal,
        'flipVertical': flipVertical,
        'zoom': zoom,
        'panX': panX,
        'panY': panY,
        'backgroundKind': backgroundKind.name,
        'backgroundBlurSigma': backgroundBlurSigma,
        'backgroundImagePath': backgroundImagePath,
        'backgroundDim': backgroundDim,
        'frameStyle': frameStyle.name,
        'frameWidthFraction': frameWidthFraction,
        'frameColorArgb': frameColorArgb,
      };

  /// Parses [toJson] output. Throws [FormatException] on bad input;
  /// missing depth fields (pre-slice projects) take the identity /
  /// colour / no-frame defaults.
  factory CanvasSettings.fromJson(Map<String, Object?> json) {
    try {
      return CanvasSettings(
        width: asInt(json['width'], 'canvas.width'),
        height: asInt(json['height'], 'canvas.height'),
        ratio: json['ratio'] == null
            ? CanvasRatio.custom
            : asEnum(CanvasRatio.values, json['ratio'], 'canvas.ratio'),
        backgroundColorArgb: asInt(
          json['backgroundColorArgb'],
          'canvas.backgroundColorArgb',
          fallback: 0xFF000000,
        ),
        cropLeft: asDouble(json['cropLeft'], 'canvas.cropLeft', fallback: 0),
        cropTop: asDouble(json['cropTop'], 'canvas.cropTop', fallback: 0),
        cropRight: asDouble(json['cropRight'], 'canvas.cropRight', fallback: 0),
        cropBottom:
            asDouble(json['cropBottom'], 'canvas.cropBottom', fallback: 0),
        rotationQuarterTurns: asInt(
          json['rotationQuarterTurns'],
          'canvas.rotationQuarterTurns',
          fallback: 0,
        ),
        rotationDegrees: asDouble(
          json['rotationDegrees'],
          'canvas.rotationDegrees',
          fallback: 0,
        ),
        flipHorizontal: asBool(
          json['flipHorizontal'],
          'canvas.flipHorizontal',
          fallback: false,
        ),
        flipVertical: asBool(
          json['flipVertical'],
          'canvas.flipVertical',
          fallback: false,
        ),
        zoom: asDouble(json['zoom'], 'canvas.zoom', fallback: 1),
        panX: asDouble(json['panX'], 'canvas.panX', fallback: 0),
        panY: asDouble(json['panY'], 'canvas.panY', fallback: 0),
        backgroundKind: json['backgroundKind'] == null
            ? CanvasBackgroundKind.colour
            : asEnum(
                CanvasBackgroundKind.values,
                json['backgroundKind'],
                'canvas.backgroundKind',
              ),
        backgroundBlurSigma: asDouble(
          json['backgroundBlurSigma'],
          'canvas.backgroundBlurSigma',
          fallback: 24,
        ),
        backgroundImagePath: asNullableString(
          json['backgroundImagePath'],
          'canvas.backgroundImagePath',
        ),
        backgroundDim: asDouble(
          json['backgroundDim'],
          'canvas.backgroundDim',
          fallback: 0,
        ),
        frameStyle: json['frameStyle'] == null
            ? CanvasFrameStyle.none
            : asEnum(
                CanvasFrameStyle.values,
                json['frameStyle'],
                'canvas.frameStyle',
              ),
        frameWidthFraction: asDouble(
          json['frameWidthFraction'],
          'canvas.frameWidthFraction',
          fallback: 0,
        ),
        frameColorArgb: asInt(
          json['frameColorArgb'],
          'canvas.frameColorArgb',
          fallback: 0xFFFFFFFF,
        ),
      );
    } on ArgumentError catch (e) {
      throw FormatException('Invalid canvas settings: ${e.message}');
    }
  }

  @override
  bool operator ==(Object other) =>
      other is CanvasSettings &&
      other.width == width &&
      other.height == height &&
      other.ratio == ratio &&
      other.backgroundColorArgb == backgroundColorArgb &&
      other.cropLeft == cropLeft &&
      other.cropTop == cropTop &&
      other.cropRight == cropRight &&
      other.cropBottom == cropBottom &&
      other.rotationQuarterTurns == rotationQuarterTurns &&
      other.rotationDegrees == rotationDegrees &&
      other.flipHorizontal == flipHorizontal &&
      other.flipVertical == flipVertical &&
      other.zoom == zoom &&
      other.panX == panX &&
      other.panY == panY &&
      other.backgroundKind == backgroundKind &&
      other.backgroundBlurSigma == backgroundBlurSigma &&
      other.backgroundImagePath == backgroundImagePath &&
      other.backgroundDim == backgroundDim &&
      other.frameStyle == frameStyle &&
      other.frameWidthFraction == frameWidthFraction &&
      other.frameColorArgb == frameColorArgb;

  @override
  int get hashCode => Object.hashAll([
        width,
        height,
        ratio,
        backgroundColorArgb,
        cropLeft,
        cropTop,
        cropRight,
        cropBottom,
        rotationQuarterTurns,
        rotationDegrees,
        flipHorizontal,
        flipVertical,
        zoom,
        panX,
        panY,
        backgroundKind,
        backgroundBlurSigma,
        backgroundImagePath,
        backgroundDim,
        frameStyle,
        frameWidthFraction,
        frameColorArgb,
      ]);

  @override
  String toString() => 'CanvasSettings(${width}x$height, ${ratio.name})';
}
