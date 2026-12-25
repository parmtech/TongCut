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

/// Immutable output-canvas settings for a project.
///
/// Width/height are the export pixel size at the "1080p-class" baseline;
/// the render/export layers scale from these, they do not redefine them.
class CanvasSettings {
  /// Creates canvas settings. Both dimensions must be positive.
  CanvasSettings({
    required this.width,
    required this.height,
    this.ratio = CanvasRatio.custom,
    this.backgroundColorArgb = 0xFF000000,
  }) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError(
        'Canvas dimensions must be positive, got ${width}x$height',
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

  /// ARGB colour shown where no clip covers the canvas.
  final int backgroundColorArgb;

  /// Width / height.
  double get aspectRatio => width / height;

  /// True when taller than wide.
  bool get isPortrait => height > width;

  /// True when wider than tall.
  bool get isLandscape => width > height;

  /// True when width equals height.
  bool get isSquare => width == height;

  /// Returns a copy with the given fields replaced.
  CanvasSettings copyWith({
    int? width,
    int? height,
    CanvasRatio? ratio,
    int? backgroundColorArgb,
  }) {
    return CanvasSettings(
      width: width ?? this.width,
      height: height ?? this.height,
      ratio: ratio ?? this.ratio,
      backgroundColorArgb: backgroundColorArgb ?? this.backgroundColorArgb,
    );
  }

  /// Serializes to the `.tongcut` JSON shape (schema v1).
  Map<String, Object?> toJson() => {
        'width': width,
        'height': height,
        'ratio': ratio.name,
        'backgroundColorArgb': backgroundColorArgb,
      };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory CanvasSettings.fromJson(Map<String, Object?> json) {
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
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CanvasSettings &&
      other.width == width &&
      other.height == height &&
      other.ratio == ratio &&
      other.backgroundColorArgb == backgroundColorArgb;

  @override
  int get hashCode => Object.hash(width, height, ratio, backgroundColorArgb);

  @override
  String toString() => 'CanvasSettings(${width}x$height, ${ratio.name})';
}
