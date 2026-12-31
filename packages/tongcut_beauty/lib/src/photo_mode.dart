/// Photo mode model (S16): crop, filter, beauty, text, stickers and
/// collage layout math for still images. Pure geometry/model — image
/// decoding and rendering belong to the platform layer.
library;

import 'dart:math' as math;

import 'beauty_params.dart';

/// Rectangle in normalised `0.0..1.0` canvas/image coordinates.
class NormRect {
  const NormRect(this.left, this.top, this.width, this.height);

  factory NormRect.fromJson(Map<String, Object?> json) => NormRect(
        (json['left']! as num).toDouble(),
        (json['top']! as num).toDouble(),
        (json['width']! as num).toDouble(),
        (json['height']! as num).toDouble(),
      );

  static const NormRect full = NormRect(0, 0, 1, 1);

  final double left;
  final double top;
  final double width;
  final double height;

  double get right => left + width;
  double get bottom => top + height;
  double get centreX => left + width / 2;
  double get centreY => top + height / 2;
  double get area => width * height;

  bool get isInsideUnitSquare =>
      left >= 0 &&
      top >= 0 &&
      right <= 1 &&
      bottom <= 1 &&
      width > 0 &&
      height > 0;

  Map<String, Object?> toJson() => <String, Object?>{
        'left': left,
        'top': top,
        'width': width,
        'height': height,
      };

  @override
  bool operator ==(Object other) =>
      other is NormRect &&
      left == other.left &&
      top == other.top &&
      width == other.width &&
      height == other.height;

  @override
  int get hashCode => Object.hash(left, top, width, height);

  @override
  String toString() => 'NormRect($left, $top, $width, $height)';
}

/// Common output aspect ratios for photo mode.
enum PhotoAspect {
  original(null, null),
  square(1, 1),
  portrait45(4, 5),
  portrait34(3, 4),
  story916(9, 16),
  landscape169(16, 9),
  landscape43(4, 3);

  const PhotoAspect(this.widthUnits, this.heightUnits);

  final int? widthUnits;
  final int? heightUnits;

  double? get ratio => widthUnits == null ? null : widthUnits! / heightUnits!;
}

/// Largest centred crop of [aspect] inside an image of
/// [imageWidth]x[imageHeight] pixels, as a normalised rect.
/// [focusX]/[focusY] (0..1) bias the crop centre, clamped to fit.
NormRect cropForAspect({
  required int imageWidth,
  required int imageHeight,
  required PhotoAspect aspect,
  double focusX = 0.5,
  double focusY = 0.5,
}) {
  if (imageWidth <= 0 || imageHeight <= 0) {
    throw ArgumentError('image dimensions must be positive');
  }
  final ratio = aspect.ratio;
  if (ratio == null) return NormRect.full;
  final imageRatio = imageWidth / imageHeight;
  double w;
  double h;
  if (imageRatio > ratio) {
    // Image wider than target: full height, narrower width.
    h = 1;
    w = ratio / imageRatio;
  } else {
    w = 1;
    h = imageRatio / ratio;
  }
  double clampCentre(double focus, double size) {
    final half = size / 2;
    return focus.clamp(half, 1 - half).toDouble();
  }

  final cx = clampCentre(focusX, w);
  final cy = clampCentre(focusY, h);
  return NormRect(cx - w / 2, cy - h / 2, w, h);
}

/// A chosen filter: own-named id plus strength 0..100. Filter
/// definitions/rendering live with the colour layer; photo mode only
/// records the choice.
class PhotoFilterChoice {
  PhotoFilterChoice({required this.filterId, this.strength = 100}) {
    BeautySettings.checkStrength(BeautyParameter.skinSmooth, strength);
  }

  factory PhotoFilterChoice.fromJson(Map<String, Object?> json) =>
      PhotoFilterChoice(
        filterId: json['filterId']! as String,
        strength: ((json['strength'] as num?) ?? 100).toInt(),
      );

  final String filterId;
  final int strength;

  double get normalisedStrength => strength / 100.0;

  Map<String, Object?> toJson() =>
      <String, Object?>{'filterId': filterId, 'strength': strength};

  @override
  bool operator ==(Object other) =>
      other is PhotoFilterChoice &&
      filterId == other.filterId &&
      strength == other.strength;

  @override
  int get hashCode => Object.hash(filterId, strength);
}

/// One applied photo-library effect (slice B, blueprint
/// 3.9): own preset id (see effect library photo category)
/// plus strength 0..100. A session carries an ordered stack,
/// applied in order after the filter, before stickers/text.
/// Additive JSON: old sessions without `effects` load with an
/// empty stack.
class PhotoEffectChoice {
  PhotoEffectChoice({required this.effectId, this.strength = 70}) {
    if (effectId.trim().isEmpty) {
      throw ArgumentError.value(effectId, 'effectId', 'must not be empty');
    }
    BeautySettings.checkStrength(BeautyParameter.skinSmooth, strength);
  }

  factory PhotoEffectChoice.fromJson(Map<String, Object?> json) =>
      PhotoEffectChoice(
        effectId: json['effectId']! as String,
        strength: ((json['strength'] as num?) ?? 70).toInt(),
      );

  final String effectId;
  final int strength;

  double get normalisedStrength => strength / 100.0;

  Map<String, Object?> toJson() =>
      <String, Object?>{'effectId': effectId, 'strength': strength};

  @override
  bool operator ==(Object other) =>
      other is PhotoEffectChoice &&
      effectId == other.effectId &&
      strength == other.strength;

  @override
  int get hashCode => Object.hash(effectId, strength);
}

/// Text overlay on a photo.
class PhotoTextOverlay {
  const PhotoTextOverlay({
    required this.id,
    required this.text,
    required this.bounds,
    this.fontSizeFraction = 0.05,
    this.colour = const RgbaColor(255, 255, 255),
    this.rotationDegrees = 0,
  });

  factory PhotoTextOverlay.fromJson(Map<String, Object?> json) =>
      PhotoTextOverlay(
        id: json['id']! as String,
        text: json['text']! as String,
        bounds: NormRect.fromJson(json['bounds']! as Map<String, Object?>),
        fontSizeFraction:
            ((json['fontSizeFraction'] as num?) ?? 0.05).toDouble(),
        colour: json['colour'] == null
            ? const RgbaColor(255, 255, 255)
            : RgbaColor.fromJson(json['colour']! as Map<String, Object?>),
        rotationDegrees: ((json['rotationDegrees'] as num?) ?? 0).toDouble(),
      );

  final String id;
  final String text;
  final NormRect bounds;

  /// Font size as a fraction of canvas height.
  final double fontSizeFraction;
  final RgbaColor colour;
  final double rotationDegrees;

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'text': text,
        'bounds': bounds.toJson(),
        'fontSizeFraction': fontSizeFraction,
        'colour': colour.toJson(),
        'rotationDegrees': rotationDegrees,
      };
}

/// Sticker overlay. [assetId] must have a licence record wherever the
/// sticker pack is defined (see templates.dart AssetLicence).
class PhotoSticker {
  const PhotoSticker({
    required this.id,
    required this.assetId,
    required this.bounds,
    this.rotationDegrees = 0,
    this.opacity = 1.0,
  }) : assert(opacity >= 0 && opacity <= 1);

  factory PhotoSticker.fromJson(Map<String, Object?> json) => PhotoSticker(
        id: json['id']! as String,
        assetId: json['assetId']! as String,
        bounds: NormRect.fromJson(json['bounds']! as Map<String, Object?>),
        rotationDegrees: ((json['rotationDegrees'] as num?) ?? 0).toDouble(),
        opacity: ((json['opacity'] as num?) ?? 1).toDouble(),
      );

  final String id;
  final String assetId;
  final NormRect bounds;
  final double rotationDegrees;
  final double opacity;

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'assetId': assetId,
        'bounds': bounds.toJson(),
        'rotationDegrees': rotationDegrees,
        'opacity': opacity,
      };
}

/// One photo being edited.
///
/// Slice 7 additions: a real multi-photo collage
/// ([collageImageRefs] are the extra photos after the main one,
/// laid out by [collageLayout] in [collageStyle]) and background
/// blur ([backgroundBlurSigma] > 0 renders a blurred cover-fill of
/// the photo behind the sharp fitted photo — classic fill blur,
/// no AI segmentation). Both render identically in preview and
/// photo export; the session only records them.
class PhotoEditSession {
  PhotoEditSession({
    required this.imageRef,
    required this.imageWidth,
    required this.imageHeight,
    this.aspect = PhotoAspect.original,
    this.crop = NormRect.full,
    this.rotationQuarterTurns = 0,
    this.flipHorizontal = false,
    this.filter,
    BeautySettings? beauty,
    List<PhotoTextOverlay> texts = const <PhotoTextOverlay>[],
    List<PhotoSticker> stickers = const <PhotoSticker>[],
    List<String> collageImageRefs = const <String>[],
    this.collageStyle = CollageStyle.grid,
    this.backgroundBlurSigma = 0,
    List<PhotoEffectChoice> effects = const <PhotoEffectChoice>[],
  })  : beauty = beauty ?? BeautySettings.identity,
        texts = List<PhotoTextOverlay>.unmodifiable(texts),
        stickers = List<PhotoSticker>.unmodifiable(stickers),
        collageImageRefs = List<String>.unmodifiable(collageImageRefs),
        effects = List<PhotoEffectChoice>.unmodifiable(effects) {
    if (imageWidth <= 0 || imageHeight <= 0) {
      throw ArgumentError('image dimensions must be positive');
    }
    if (!crop.isInsideUnitSquare) {
      throw ArgumentError.value(crop, 'crop', 'must lie inside the image');
    }
    if (collageImageRefs.length > 8) {
      throw ArgumentError.value(
        collageImageRefs.length,
        'collageImageRefs',
        'collage supports 1..9 photos total',
      );
    }
    if (collageImageRefs.any((ref) => ref.trim().isEmpty)) {
      throw ArgumentError.value(
        collageImageRefs,
        'collageImageRefs',
        'refs must not be empty',
      );
    }
    if (!backgroundBlurSigma.isFinite ||
        backgroundBlurSigma < 0 ||
        backgroundBlurSigma > 50) {
      throw ArgumentError.value(
        backgroundBlurSigma,
        'backgroundBlurSigma',
        'must be within 0..50',
      );
    }
  }

  factory PhotoEditSession.fromJson(Map<String, Object?> json) =>
      PhotoEditSession(
        imageRef: json['imageRef']! as String,
        imageWidth: (json['imageWidth']! as num).toInt(),
        imageHeight: (json['imageHeight']! as num).toInt(),
        aspect: PhotoAspect.values
            .byName((json['aspect'] as String?) ?? PhotoAspect.original.name),
        crop: json['crop'] == null
            ? NormRect.full
            : NormRect.fromJson(json['crop']! as Map<String, Object?>),
        rotationQuarterTurns:
            ((json['rotationQuarterTurns'] as num?) ?? 0).toInt(),
        flipHorizontal: (json['flipHorizontal'] as bool?) ?? false,
        filter: json['filter'] == null
            ? null
            : PhotoFilterChoice.fromJson(
                json['filter']! as Map<String, Object?>),
        beauty: json['beauty'] == null
            ? null
            : BeautySettings.fromJson(json['beauty']! as Map<String, Object?>),
        texts: ((json['texts'] as List<Object?>?) ?? const [])
            .map((t) => PhotoTextOverlay.fromJson(t! as Map<String, Object?>))
            .toList(),
        stickers: ((json['stickers'] as List<Object?>?) ?? const [])
            .map((s) => PhotoSticker.fromJson(s! as Map<String, Object?>))
            .toList(),
        collageImageRefs:
            ((json['collageImageRefs'] as List<Object?>?) ?? const [])
                .map((r) => r! as String)
                .toList(),
        collageStyle: CollageStyle.values.byName(
          (json['collageStyle'] as String?) ?? CollageStyle.grid.name,
        ),
        backgroundBlurSigma:
            ((json['backgroundBlurSigma'] as num?) ?? 0).toDouble(),
        effects: ((json['effects'] as List<Object?>?) ?? const [])
            .map((e) => PhotoEffectChoice.fromJson(e! as Map<String, Object?>))
            .toList(),
      );

  /// Opaque reference to the source image (path/asset id), owned by the
  /// caller. No image bytes pass through this layer.
  final String imageRef;
  final int imageWidth;
  final int imageHeight;
  final PhotoAspect aspect;
  final NormRect crop;

  /// Clockwise quarter turns, normalised by [normalisedQuarterTurns].
  final int rotationQuarterTurns;
  final bool flipHorizontal;
  final PhotoFilterChoice? filter;
  final BeautySettings beauty;
  final List<PhotoTextOverlay> texts;
  final List<PhotoSticker> stickers;

  /// Extra collage photos after the main [imageRef] (0 = single
  /// photo, up to 8 = 9-photo collage).
  final List<String> collageImageRefs;
  final CollageStyle collageStyle;

  /// Background-blur strength (Gaussian sigma in output pixels);
  /// 0 = off. See the class doc for the exact rendering.
  final double backgroundBlurSigma;

  /// Ordered photo-effect stack (slice B); empty = none.
  final List<PhotoEffectChoice> effects;

  /// Total photos in the collage (main + extras); 1 = no collage.
  int get collageCount => 1 + collageImageRefs.length;

  bool get isCollage => collageImageRefs.isNotEmpty;

  /// All collage photo refs in cell order (main first).
  List<String> get collageRefs => [imageRef, ...collageImageRefs];

  int get normalisedQuarterTurns => ((rotationQuarterTurns % 4) + 4) % 4;

  /// Output pixel size after crop (before rotation swap).
  ({int width, int height}) get croppedPixelSize => (
        width: (imageWidth * crop.width).round(),
        height: (imageHeight * crop.height).round(),
      );

  /// Output pixel size after crop and quarter-turn rotation.
  ///
  /// With background blur on and a chosen [aspect], the aspect is
  /// the canvas: the sharp photo is fitted inside it and the
  /// blurred cover-fill shows in the margins (long edge = the
  /// cropped photo's long edge). Aspect `original` keeps the
  /// cropped size, so no margin shows — the UI says to pick an
  /// aspect for the blur to be visible.
  ({int width, int height}) get outputPixelSize {
    final size = croppedPixelSize;
    final rotated = normalisedQuarterTurns.isOdd
        ? (width: size.height, height: size.width)
        : size;
    final ratio = aspect.ratio;
    if (backgroundBlurSigma <= 0 || ratio == null || isCollage) {
      return rotated;
    }
    final longEdge = math.max(rotated.width, rotated.height);
    return ratio >= 1
        ? (width: longEdge, height: math.max(1, (longEdge / ratio).round()))
        : (width: math.max(1, (longEdge * ratio).round()), height: longEdge);
  }

  PhotoEditSession withAspect(PhotoAspect newAspect,
          {double focusX = 0.5, double focusY = 0.5}) =>
      PhotoEditSession(
        imageRef: imageRef,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
        aspect: newAspect,
        // With background blur on, the aspect is the canvas and
        // the photo stays uncropped inside it (blurred margins);
        // cropping to the aspect would leave no margin to blur.
        crop: backgroundBlurSigma > 0
            ? crop
            : cropForAspect(
                imageWidth: imageWidth,
                imageHeight: imageHeight,
                aspect: newAspect,
                focusX: focusX,
                focusY: focusY,
              ),
        rotationQuarterTurns: rotationQuarterTurns,
        flipHorizontal: flipHorizontal,
        filter: filter,
        beauty: beauty,
        texts: texts,
        stickers: stickers,
        collageImageRefs: collageImageRefs,
        collageStyle: collageStyle,
        backgroundBlurSigma: backgroundBlurSigma,
        effects: effects,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'imageRef': imageRef,
        'imageWidth': imageWidth,
        'imageHeight': imageHeight,
        'aspect': aspect.name,
        'crop': crop.toJson(),
        'rotationQuarterTurns': rotationQuarterTurns,
        'flipHorizontal': flipHorizontal,
        'filter': filter?.toJson(),
        'beauty': beauty.toJson(),
        'texts': texts.map((t) => t.toJson()).toList(),
        'stickers': stickers.map((s) => s.toJson()).toList(),
        'collageImageRefs': collageImageRefs,
        'collageStyle': collageStyle.name,
        'backgroundBlurSigma': backgroundBlurSigma,
        if (effects.isNotEmpty)
          'effects': effects.map((e) => e.toJson()).toList(),
      };
}

/// Collage arrangement styles.
enum CollageStyle {
  /// Near-square grid (columns = ceil(sqrt(n))).
  grid,

  /// Single row.
  row,

  /// Single column.
  column,

  /// First photo large on the left, the rest stacked on the right.
  heroLeft,
}

/// Compute cell rects for [count] photos on a unit canvas.
///
/// [gap] is the spacing between cells as a fraction of canvas size;
/// [padding] insets the whole collage. Rects are returned in reading
/// order and never overlap; together with gaps/padding they tile the
/// canvas exactly (within floating-point tolerance).
List<NormRect> collageLayout({
  required int count,
  CollageStyle style = CollageStyle.grid,
  double gap = 0.01,
  double padding = 0.0,
}) {
  if (count < 1 || count > 9) {
    throw ArgumentError.value(count, 'count', 'collage supports 1..9 photos');
  }
  if (gap < 0 || gap >= 0.25) {
    throw ArgumentError.value(gap, 'gap', 'must be 0.0..<0.25');
  }
  if (padding < 0 || padding >= 0.25) {
    throw ArgumentError.value(padding, 'padding', 'must be 0.0..<0.25');
  }
  final inner = 1 - 2 * padding;
  if (count == 1) {
    return <NormRect>[NormRect(padding, padding, inner, inner)];
  }

  List<NormRect> gridCells(int columns, int rows, int total) {
    final cellW = (inner - gap * (columns - 1)) / columns;
    final cellH = (inner - gap * (rows - 1)) / rows;
    return <NormRect>[
      for (var i = 0; i < total; i++)
        NormRect(
          padding + (i % columns) * (cellW + gap),
          padding + (i ~/ columns) * (cellH + gap),
          cellW,
          cellH,
        ),
    ];
  }

  switch (style) {
    case CollageStyle.row:
      return gridCells(count, 1, count);
    case CollageStyle.column:
      return gridCells(1, count, count);
    case CollageStyle.grid:
      final columns = math.sqrt(count).ceil();
      final rows = (count / columns).ceil();
      return gridCells(columns, rows, count);
    case CollageStyle.heroLeft:
      final heroW = (inner - gap) * 0.6;
      final sideW = inner - gap - heroW;
      final rest = count - 1;
      final sideH = (inner - gap * (rest - 1)) / rest;
      return <NormRect>[
        NormRect(padding, padding, heroW, inner),
        for (var i = 0; i < rest; i++)
          NormRect(
              padding + heroW + gap, padding + i * (sideH + gap), sideW, sideH),
      ];
  }
}
