/// Effect-graph intermediate representation (IR) for TongCut S7.
///
/// A [RenderGraph] is one source clip plus an ordered list of effect
/// nodes. The same graph compiles to (a) the export FFmpeg filtergraph
/// at full canvas size and (b) the preview descriptor at proxy scale —
/// see `compiler.dart` / `preview.dart`. There is exactly one compiler
/// code path; preview and export differ only in target dimensions, so
/// parity holds by construction rather than by keeping two
/// implementations in sync.
///
/// Node constructors deliberately do NOT throw on out-of-range values:
/// [validateGraph] (validation.dart) collects every problem at once so
/// the UI can show all honest errors together. Compiling an invalid
/// graph throws; nothing is silently clamped or dropped.
library;

import 'dart:convert';

import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_motion/tongcut_motion.dart' as motion;

/// The source media a graph reads from (input 0 of the FFmpeg command).
class SourceClip {
  const SourceClip({
    required this.inputPath,
    required this.width,
    required this.height,
    required this.duration,
    this.sourceIn = Duration.zero,
    this.hasAudio = true,
    this.fps = 30,
    this.timelineDuration,
    this.reversed = false,
    this.freezeFrame = false,
  });

  /// Path/URI passed to FFmpeg as `-i <inputPath>`.
  final String inputPath;

  /// Source pixel dimensions (probed by tongcut_media upstream).
  final int width;
  final int height;

  /// How much timeline the clip occupies; source is read from
  /// [sourceIn] for this long.
  final Duration duration;
  final Duration sourceIn;

  /// Whether input 0 has an audio stream to map/process.
  final bool hasAudio;

  /// Source frame rate; used for the background-canvas `color` source
  /// when a transform composites over it.
  final double fps;

  /// Timeline length after speed retiming (N4b), when it differs from
  /// the source span [duration] (clip speed / speed curve). The
  /// compiler sizes background/transparent-canvas sources with this
  /// so a slowed clip is not cut off by its own background.
  final Duration? timelineDuration;

  /// Play the trimmed source window backwards. The compiler
  /// reverses in bounded chunks (split -> reverse each chunk ->
  /// concat in reverse chunk order; byte-identical output to a
  /// whole-window `reverse`, memory bounded by one chunk), for
  /// both video and audio.
  final bool reversed;

  /// Hold the single frame at [sourceIn] for [timelineDuration]
  /// (audio is silence). [duration] is then just the one-frame
  /// source read; the hold length is [timelineDuration].
  final bool freezeFrame;

  /// Effective timeline length: [timelineDuration] or [duration].
  Duration get effectiveTimelineDuration => timelineDuration ?? duration;

  Map<String, Object?> toJson() => {
        'inputPath': inputPath,
        'width': width,
        'height': height,
        'durationMs': duration.inMilliseconds,
        'sourceInMs': sourceIn.inMilliseconds,
        'hasAudio': hasAudio,
        'fps': fps,
        'timelineDurationMs': timelineDuration?.inMilliseconds,
        'reversed': reversed,
        'freezeFrame': freezeFrame,
      };

  factory SourceClip.fromJson(Map<String, Object?> json) => SourceClip(
        inputPath: _reqString(json, 'inputPath'),
        width: _reqInt(json, 'width'),
        height: _reqInt(json, 'height'),
        duration: Duration(milliseconds: _reqInt(json, 'durationMs')),
        sourceIn: Duration(milliseconds: _optInt(json, 'sourceInMs', 0)),
        hasAudio: _optBool(json, 'hasAudio', true),
        fps: _optDouble(json, 'fps', 30),
        timelineDuration: json['timelineDurationMs'] == null
            ? null
            : Duration(milliseconds: _optInt(json, 'timelineDurationMs', 0)),
        reversed: _optBool(json, 'reversed', false),
        freezeFrame: _optBool(json, 'freezeFrame', false),
      );
}

/// What fills the canvas where the base clip does not cover it.
/// Mirrors tongcut_core's CanvasBackgroundKind (render stays
/// core-free; the app maps between them in graphForClip).
enum CanvasBackgroundKind { colour, blur, image }

/// Frame border style. Mirrors tongcut_core's CanvasFrameStyle.
enum CanvasFrameStyle { none, solid, double }

/// Output canvas the clip is composited onto (export pixel size),
/// plus the canvas-depth state (crop/flip/rotate/zoom/pan,
/// background, frame) the compiler applies to the base clip before
/// the effect nodes. Defaults are the pre-slice identity, so old
/// graphs compile byte-identically.
class RenderCanvas {
  const RenderCanvas({
    required this.width,
    required this.height,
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
  });

  final int width;
  final int height;

  /// ARGB background shown around a scaled/rotated/transparent clip.
  final int backgroundColorArgb;

  /// Crop insets as fractions of the source frame.
  final double cropLeft;
  final double cropTop;
  final double cropRight;
  final double cropBottom;

  /// Clockwise quarter turns (0-3) and fine rotation (-45..45 deg).
  final int rotationQuarterTurns;
  final double rotationDegrees;

  final bool flipHorizontal;
  final bool flipVertical;

  /// Foreground scale relative to fit-to-canvas; pan offsets are
  /// fractions of canvas width/height.
  final double zoom;
  final double panX;
  final double panY;

  final CanvasBackgroundKind backgroundKind;

  /// gblur sigma at canvas size (compiler scales with target).
  final double backgroundBlurSigma;

  /// Still-image background path. The compiler emits a
  /// `[canvasbg]` input pad for it; the caller (export planner /
  /// preview frame extraction) supplies that input cover-scaled
  /// to the target — the graph itself stays single-source.
  final String? backgroundImagePath;

  /// Darkening of a blur/image background, 0..0.9.
  final double backgroundDim;

  final CanvasFrameStyle frameStyle;

  /// Border thickness as a fraction of the canvas short side.
  final double frameWidthFraction;
  final int frameColorArgb;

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

  bool get hasFrame =>
      frameStyle != CanvasFrameStyle.none && frameWidthFraction > 0;

  /// Pre-slice default state (identity, colour bg, no frame).
  bool get isPlain =>
      transformIsIdentity &&
      backgroundKind == CanvasBackgroundKind.colour &&
      !hasFrame;

  Map<String, Object?> toJson() => {
        'width': width,
        'height': height,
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

  factory RenderCanvas.fromJson(Map<String, Object?> json) {
    T enumOr<T extends Enum>(List<T> values, String key, T fallback) {
      final raw = json[key];
      if (raw == null) return fallback;
      for (final v in values) {
        if (v.name == raw) return v;
      }
      throw FormatException('Field "$key" has unknown value: $raw');
    }

    return RenderCanvas(
      width: _reqInt(json, 'width'),
      height: _reqInt(json, 'height'),
      backgroundColorArgb: _optInt(json, 'backgroundColorArgb', 0xFF000000),
      cropLeft: _optDouble(json, 'cropLeft', 0),
      cropTop: _optDouble(json, 'cropTop', 0),
      cropRight: _optDouble(json, 'cropRight', 0),
      cropBottom: _optDouble(json, 'cropBottom', 0),
      rotationQuarterTurns: _optInt(json, 'rotationQuarterTurns', 0),
      rotationDegrees: _optDouble(json, 'rotationDegrees', 0),
      flipHorizontal: _optBool(json, 'flipHorizontal', false),
      flipVertical: _optBool(json, 'flipVertical', false),
      zoom: _optDouble(json, 'zoom', 1),
      panX: _optDouble(json, 'panX', 0),
      panY: _optDouble(json, 'panY', 0),
      backgroundKind: enumOr(
        CanvasBackgroundKind.values,
        'backgroundKind',
        CanvasBackgroundKind.colour,
      ),
      backgroundBlurSigma: _optDouble(json, 'backgroundBlurSigma', 24),
      backgroundImagePath: _optString(json, 'backgroundImagePath'),
      backgroundDim: _optDouble(json, 'backgroundDim', 0),
      frameStyle: enumOr(
        CanvasFrameStyle.values,
        'frameStyle',
        CanvasFrameStyle.none,
      ),
      frameWidthFraction: _optDouble(json, 'frameWidthFraction', 0),
      frameColorArgb: _optInt(json, 'frameColorArgb', 0xFFFFFFFF),
    );
  }
}

/// Base type for every effect node. Sealed so the compiler and the
/// (future, platform-layer) GPU preview must handle every node kind.
sealed class EffectNode {
  const EffectNode();

  /// Stable discriminator used in JSON and preview node summaries.
  String get type;

  Map<String, Object?> toJson();

  static EffectNode fromJson(Map<String, Object?> json) {
    final type = _reqString(json, 'type');
    return switch (type) {
      'crop' => CropNode.fromJson(json),
      'transform' => TransformNode.fromJson(json),
      'colourEq' => ColourEqNode.fromJson(json),
      'filterPreset' => FilterPresetNode.fromJson(json),
      'colourGrade' => ColourGradeNode.fromJson(json),
      'motionTransform' => MotionTransformNode.fromJson(json),
      'blur' => BlurNode.fromJson(json),
      'denoise' => DenoiseNode.fromJson(json),
      'effectKeyframes' => EffectKeyframesNode.fromJson(json),
      'textOverlay' => TextOverlayNode.fromJson(json),
      'audio' => AudioNode.fromJson(json),
      _ => throw FormatException('Unknown effect node type: "$type"'),
    };
  }
}

/// Crop to a normalized rectangle of the source frame.
///
/// Fractions (0..1) rather than pixels, so the same node means the same
/// thing at export size and at proxy scale. At most one crop per graph
/// (a second crop's fractions would be ambiguous); validation enforces.
class CropNode extends EffectNode {
  const CropNode({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
  });

  final double left;
  final double top;
  final double width;
  final double height;

  @override
  String get type => 'crop';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'left': left,
        'top': top,
        'width': width,
        'height': height,
      };

  factory CropNode.fromJson(Map<String, Object?> json) => CropNode(
        left: _reqDouble(json, 'left'),
        top: _reqDouble(json, 'top'),
        width: _reqDouble(json, 'width'),
        height: _reqDouble(json, 'height'),
      );
}

/// Scale / rotate / opacity, composited centred over the canvas
/// background. [scale] is relative to fit-to-canvas (1.0 = as large as
/// fits without cropping). At most one transform per graph.
class TransformNode extends EffectNode {
  const TransformNode({
    this.scale = 1.0,
    this.rotationDegrees = 0.0,
    this.opacity = 1.0,
  });

  final double scale;
  final double rotationDegrees;
  final double opacity;

  bool get isIdentity => scale == 1.0 && rotationDegrees == 0 && opacity == 1.0;

  @override
  String get type => 'transform';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'scale': scale,
        'rotationDegrees': rotationDegrees,
        'opacity': opacity,
      };

  factory TransformNode.fromJson(Map<String, Object?> json) => TransformNode(
        scale: _optDouble(json, 'scale', 1),
        rotationDegrees: _optDouble(json, 'rotationDegrees', 0),
        opacity: _optDouble(json, 'opacity', 1),
      );
}

/// Animated layer transform (N4b): tongcut_motion keyframe tracks
/// (position X/Y as fractions of canvas width/height, scale relative
/// to fit-to-canvas, rotation degrees clockwise, opacity 0..1) over
/// clip-local timeline seconds, on top of a static [base] state for
/// properties without a track.
///
/// One graph drives both sides: preview resolves [evaluateAt] at the
/// playhead into shader uniforms / CPU reference geometry, export
/// compiles the identical tracks to per-frame FFmpeg expressions
/// (scale `eval=frame`, rotate angle, geq alpha, overlay x/y). The
/// polynomial easings (linear/hold/easeIn/easeOut/easeInOut) are
/// exact in both; cubic-bezier tracks compile to a piecewise-linear
/// expression sampled per segment (documented approximation, error
/// bounded by the sample density in the compiler).
class MotionTransformNode extends EffectNode {
  const MotionTransformNode({
    this.base = motion.TransformState.identity,
    this.tracks = const motion.TransformKeyframeTracks(),
  });

  /// Static state for properties without a keyframe track.
  final motion.TransformState base;

  /// Keyframe tracks; a present track overrides [base] for its
  /// property at every time (clamped to the keyframed range).
  final motion.TransformKeyframeTracks tracks;

  bool get isIdentity => base.isIdentity && tracks.isEmpty;

  bool get isAnimated => !tracks.isEmpty;

  /// Resolved layer state at clip-local timeline [seconds].
  motion.TransformState evaluateAt(double seconds) {
    final animated = tracks.evaluate(seconds);
    return motion.TransformState(
      offsetX: tracks.offsetX == null ? base.offsetX : animated.offsetX,
      offsetY: tracks.offsetY == null ? base.offsetY : animated.offsetY,
      scale: tracks.scale == null ? base.scale : animated.scale,
      rotationDegrees: tracks.rotationDegrees == null
          ? base.rotationDegrees
          : animated.rotationDegrees,
      opacity: tracks.opacity == null ? base.opacity : animated.opacity,
      blurSigma: tracks.blurSigma == null ? base.blurSigma : animated.blurSigma,
    );
  }

  @override
  String get type => 'motionTransform';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'base': base.toJson(),
        'tracks': tracks.toJson(),
      };

  factory MotionTransformNode.fromJson(Map<String, Object?> json) {
    Map<String, Object?> section(String key) {
      final raw = json[key];
      if (raw == null) return const {};
      if (raw is Map) return raw.map((k, v) => MapEntry(k.toString(), v));
      throw FormatException('motionTransform.$key must be an object');
    }

    try {
      return MotionTransformNode(
        base: motion.TransformState.fromJson(section('base')),
        tracks: motion.TransformKeyframeTracks.fromJson(section('tracks')),
      );
    } on ArgumentError catch (e) {
      throw FormatException('motionTransform is invalid: $e');
    }
  }

  @override
  bool operator ==(Object other) =>
      other is MotionTransformNode &&
      other.base == base &&
      other.tracks == tracks;

  @override
  int get hashCode => Object.hash(base, tracks);
}

/// Resolved colour parameters: what a [ColourEqNode] or a
/// [FilterPresetNode] ultimately asks the LGPL colour filters for
/// (`colorbalance` brightness, `curves` contrast, `hue`
/// saturation/rotation — the GPL `eq` filter is absent from the
/// pinned LGPL FFmpeg build, J1).
class ColourParams {
  const ColourParams({
    this.brightness = 0.0,
    this.contrast = 1.0,
    this.saturation = 1.0,
    this.hueDegrees = 0.0,
    this.hueSaturation = 1.0,
  });

  /// Additive RGB brightness, -1..1 (colorbalance; saturates at 0.7).
  final double brightness;

  /// Contrast around mid-grey, UI range 0..2 (1 = identity, curves).
  final double contrast;

  /// Saturation, 0..3 (1 = identity, 0 = greyscale, hue filter).
  final double saturation;

  /// `hue` rotation in degrees (0 = identity).
  final double hueDegrees;

  /// `hue` saturation multiplier (1 = identity).
  final double hueSaturation;

  bool get colourIsIdentity =>
      brightness == 0 && contrast == 1.0 && saturation == 1.0;
  bool get hueIsIdentity => hueDegrees == 0 && hueSaturation == 1.0;
  bool get isIdentity => colourIsIdentity && hueIsIdentity;

  /// Interpolates from identity toward this value by [intensity] 0..1.
  ColourParams scaledBy(double intensity) => ColourParams(
        brightness: brightness * intensity,
        contrast: 1 + (contrast - 1) * intensity,
        saturation: 1 + (saturation - 1) * intensity,
        hueDegrees: hueDegrees * intensity,
        hueSaturation: 1 + (hueSaturation - 1) * intensity,
      );

  Map<String, Object?> toJson() => {
        'brightness': brightness,
        'contrast': contrast,
        'saturation': saturation,
        'hueDegrees': hueDegrees,
        'hueSaturation': hueSaturation,
      };
}

/// Manual colour adjustment (brightness / contrast / saturation).
class ColourEqNode extends EffectNode {
  const ColourEqNode({
    this.brightness = 0.0,
    this.contrast = 1.0,
    this.saturation = 1.0,
  });

  final double brightness;
  final double contrast;
  final double saturation;

  ColourParams get params => ColourParams(
        brightness: brightness,
        contrast: contrast,
        saturation: saturation,
      );

  @override
  String get type => 'colourEq';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'brightness': brightness,
        'contrast': contrast,
        'saturation': saturation,
      };

  factory ColourEqNode.fromJson(Map<String, Object?> json) => ColourEqNode(
        brightness: _optDouble(json, 'brightness', 0),
        contrast: _optDouble(json, 'contrast', 1),
        saturation: _optDouble(json, 'saturation', 1),
      );
}

/// Built-in filter presets. A preset is nothing but named
/// [ColourParams] (colorbalance/curves/hue) — no LUT files, no
/// hidden magic — so a
/// preset and a manual EQ with the same resolved params compile to the
/// identical filtergraph fragment.
enum FilterPreset {
  vivid(ColourParams(brightness: 0.02, contrast: 1.15, saturation: 1.35)),
  warm(
    ColourParams(
      brightness: 0.03,
      contrast: 1.05,
      saturation: 1.15,
      hueDegrees: -10,
      hueSaturation: 1.05,
    ),
  ),
  cool(ColourParams(contrast: 1.05, saturation: 0.95, hueDegrees: 12)),
  mono(ColourParams(contrast: 1.1, saturation: 0)),
  faded(ColourParams(brightness: 0.08, contrast: 0.85, saturation: 0.7)),
  dramatic(ColourParams(brightness: -0.05, contrast: 1.3, saturation: 1.1));

  const FilterPreset(this.params);

  /// Full-strength (intensity 1.0) parameters.
  final ColourParams params;

  static FilterPreset byName(String name) {
    for (final preset in values) {
      if (preset.name == name) return preset;
    }
    throw FormatException(
      'Unknown filter preset: "$name" '
      '(known: ${values.map((p) => p.name).join(', ')})',
    );
  }
}

/// A [FilterPreset] applied at [intensity] 0..1 (0 = identity).
class FilterPresetNode extends EffectNode {
  const FilterPresetNode({required this.preset, this.intensity = 1.0});

  final FilterPreset preset;
  final double intensity;

  /// Parameters actually compiled, after intensity interpolation.
  ColourParams get resolvedParams => preset.params.scaledBy(intensity);

  @override
  String get type => 'filterPreset';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'preset': preset.name,
        'intensity': intensity,
      };

  factory FilterPresetNode.fromJson(Map<String, Object?> json) =>
      FilterPresetNode(
        preset: FilterPreset.byName(_reqString(json, 'preset')),
        intensity: _optDouble(json, 'intensity', 1),
      );
}

/// Full colour grade (N4a + colour wheels): the tongcut_colour
/// model — adjustment sliders, per-hue HSL, master/R/G/B tone
/// curves, lift/gamma/gain colour wheels and an optional `.cube`
/// 3D LUT — carried in the render graph so preview and export
/// compile the identical grade. The same node is the grade an
/// adjustment-layer clip carries (app-side property), so a clip
/// grade and a layer grade can never drift into two models.
///
/// Export compiles, in this order, the package's FFmpeg filters:
/// adjustment chain, `huesaturation` per HSL band, one `curves`
/// filter, one `colorbalance` for the wheels (shadows=lift,
/// midtones=gamma, highlights=gain), then `lut3d` (split/blend
/// at partial [lutIntensity]).
/// Preview: the GPU shader stage carries the basic
/// brightness/contrast/saturation part; when any advanced part is
/// active the preview program routes to the CPU reference, which
/// applies the full grade to the still frame (documented
/// approximations of the FFmpeg filters, not pixel-identical;
/// on-device GPU parity NOT RUN).
///
/// Unlike the other nodes, the colour model constructors throw on
/// out-of-range sliders (tongcut_colour validates eagerly), so a
/// grade node is always in range; [validateGraph] still checks the
/// LUT fields this node adds.
class ColourGradeNode extends EffectNode {
  ColourGradeNode({
    colour.ColourAdjustment? adjustment,
    colour.HslAdjustments? hsl,
    this.curves = const colour.CurveSet(),
    colour.ColourWheels? wheels,
    this.lutPath,
    this.lutName,
    this.lutIntensity = 1.0,
  })  : adjustment = adjustment ?? colour.ColourAdjustment(),
        hsl = hsl ?? colour.HslAdjustments(),
        wheels = wheels ?? colour.ColourWheels();

  final colour.ColourAdjustment adjustment;
  final colour.HslAdjustments hsl;
  final colour.CurveSet curves;

  /// Lift (shadows) / gamma (midtones) / gain (highlights)
  /// colour wheels; identity when centred.
  final colour.ColourWheels wheels;

  /// Real file path of the `.cube` LUT at export/preview time (the
  /// app installs bundled/imported LUTs to app storage and stores
  /// that path), or null for no LUT.
  final String? lutPath;

  /// Display name (bundled catalogue name or imported file name).
  final String? lutName;

  /// LUT blend 0..1 (1 = full LUT, 0 = no-op).
  final double lutIntensity;

  bool get hasLut => lutPath != null && lutPath!.isNotEmpty && lutIntensity > 0;

  bool get isIdentity =>
      adjustment.isIdentity &&
      hsl.isIdentity &&
      curves.isIdentity &&
      wheels.isIdentity &&
      !hasLut;

  /// Basic stage the GPU shader can carry exactly (same mapping the
  /// adjustment chain compiles to: brightness slider/200 additive,
  /// contrast/saturation 1 + slider/100).
  ColourParams get basicParams => ColourParams(
        brightness: adjustment.brightness / 200,
        contrast: 1 + adjustment.contrast / 100,
        saturation: 1 + adjustment.saturation / 100,
      );

  /// True when anything beyond brightness/contrast/saturation is
  /// active — the part the fixed GPU shader cannot carry and the
  /// CPU preview reference applies instead.
  /// Advanced point-operation parts (everything except the
  /// spatial vignette/sharpness/grain): these bake into the
  /// preview grade LUT (see shader_preview.dart).
  bool get hasAdvancedPointParts =>
      adjustment.exposure != 0 ||
      adjustment.highlights != 0 ||
      adjustment.shadows != 0 ||
      adjustment.temperature != 0 ||
      adjustment.tint != 0 ||
      adjustment.fade != 0 ||
      !hsl.isIdentity ||
      !curves.isIdentity ||
      !wheels.isIdentity ||
      hasLut;

  bool get hasAdvanced =>
      adjustment.exposure != 0 ||
      adjustment.highlights != 0 ||
      adjustment.shadows != 0 ||
      adjustment.temperature != 0 ||
      adjustment.tint != 0 ||
      adjustment.sharpness != 0 ||
      adjustment.vignette != 0 ||
      adjustment.grain != 0 ||
      adjustment.fade != 0 ||
      !hsl.isIdentity ||
      !curves.isIdentity ||
      !wheels.isIdentity ||
      hasLut;

  /// Ordered linear FFmpeg filters for the grade, excluding a
  /// partial-intensity LUT (which needs a split/blend graph; see
  /// [lutGraphFragment]). A full-intensity LUT is linear and is
  /// included last.
  /// [includeLut] false drops even a full-intensity LUT from the
  /// linear chain (adjustment-layer export applies the LUT inside
  /// its split/blend fragment so opacity + time gating hold).
  List<String> toFfmpegFilters({bool includeLut = true}) {
    final filters = <String>[
      ...adjustment.toFfmpegFilters(),
      ...hsl.toFfmpegFilters(),
    ];
    final curveFilter = curves.toFfmpegFilter();
    if (curveFilter != null) filters.add(curveFilter);
    final wheelFilter = wheels.toFfmpegFilter();
    if (wheelFilter != null) filters.add(wheelFilter);
    if (includeLut && hasLut && lutIntensity >= 1) {
      filters.add(colour.CubeLut.ffmpegFilterForPath(lutPath!));
    }
    return filters;
  }

  /// Split/blend filtergraph fragment for a partial-intensity LUT,
  /// or null when the LUT is absent/full/zero (linear or no-op).
  String? lutGraphFragment({
    required String inputLabel,
    required String outputLabel,
    required String scratchPrefix,
  }) {
    if (!hasLut || lutIntensity >= 1) return null;
    return colour.CubeLut.ffmpegGraphWithIntensity(
      inputLabel: inputLabel,
      outputLabel: outputLabel,
      path: lutPath!,
      intensity: lutIntensity,
      scratchPrefix: scratchPrefix,
    );
  }

  /// Grade scaled toward identity by [factor] 0..1 (every tool
  /// lerped, LUT intensity multiplied). Adjustment-layer export
  /// uses a true split/blend for opacity instead; this is the
  /// documented approximation for paths that can only carry a
  /// linear grade, and the preview stage's fallback maths.
  ColourGradeNode scaledBy(double factor) {
    if (factor < 0 || factor > 1) {
      throw ArgumentError.value(factor, 'factor', 'must be in 0..1');
    }
    if (factor == 1) return this;
    return ColourGradeNode(
      adjustment: adjustment.scaled(factor),
      hsl: hsl.scaled(factor),
      curves: curves.scaled(factor),
      wheels: wheels.scaled(factor),
      lutPath: lutPath,
      lutName: lutName,
      lutIntensity: lutIntensity * factor,
    );
  }

  ColourGradeNode copyWith({
    colour.ColourAdjustment? adjustment,
    colour.HslAdjustments? hsl,
    colour.CurveSet? curves,
    colour.ColourWheels? wheels,
    String? lutPath,
    String? lutName,
    double? lutIntensity,
    bool clearLut = false,
  }) =>
      ColourGradeNode(
        adjustment: adjustment ?? this.adjustment,
        hsl: hsl ?? this.hsl,
        curves: curves ?? this.curves,
        wheels: wheels ?? this.wheels,
        lutPath: clearLut ? null : (lutPath ?? this.lutPath),
        lutName: clearLut ? null : (lutName ?? this.lutName),
        lutIntensity: lutIntensity ?? this.lutIntensity,
      );

  @override
  String get type => 'colourGrade';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'adjustment': adjustment.toJson(),
        'hsl': hsl.toJson(),
        'curves': curves.toJson(),
        // Omitted when identity so pre-wheels project files and
        // graph hashes for un-wheeled grades stay byte-identical.
        if (!wheels.isIdentity) 'wheels': wheels.toJson(),
        'lutPath': lutPath,
        'lutName': lutName,
        'lutIntensity': lutIntensity,
      };

  factory ColourGradeNode.fromJson(Map<String, Object?> json) {
    Map<String, Object?> section(String key) {
      final raw = json[key];
      if (raw == null) return const {};
      if (raw is Map) return raw.map((k, v) => MapEntry(k.toString(), v));
      throw FormatException('colourGrade.$key must be an object, got $raw');
    }

    return ColourGradeNode(
      adjustment: colour.ColourAdjustment.fromJson(section('adjustment')),
      hsl: colour.HslAdjustments.fromJson(section('hsl')),
      curves: colour.CurveSet.fromJson(section('curves')),
      wheels: colour.ColourWheels.fromJson(section('wheels')),
      lutPath: _optString(json, 'lutPath'),
      lutName: _optString(json, 'lutName'),
      lutIntensity: _optDouble(json, 'lutIntensity', 1),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ColourGradeNode &&
      other.adjustment == adjustment &&
      other.hsl == hsl &&
      other.curves == curves &&
      other.wheels == wheels &&
      other.lutPath == lutPath &&
      other.lutName == lutName &&
      other.lutIntensity == lutIntensity;

  @override
  int get hashCode => Object.hash(
        adjustment,
        hsl,
        curves,
        wheels,
        lutPath,
        lutName,
        lutIntensity,
      );
}

/// Gaussian blur (J1): compiles to LGPL `gblur`, replacing the GPL
/// `boxblur` filter absent from the pinned LGPL FFmpeg build.
/// [sigma] is in pixels at the compiled target size; 0 = no-op.
/// The single-pass GPU shader cannot blur, so shader preview marks
/// graphs with a blur node unsupported (FFmpeg proxy preview path)
/// instead of showing the unblurred clip.
class BlurNode extends EffectNode {
  const BlurNode({this.sigma = 0});

  final double sigma;

  @override
  String get type => 'blur';

  @override
  Map<String, Object?> toJson() => {'type': type, 'sigma': sigma};

  factory BlurNode.fromJson(Map<String, Object?> json) =>
      BlurNode(sigma: _optDouble(json, 'sigma', 0));
}

/// Denoise (J1): compiles to LGPL `nlmeans`, replacing the GPL
/// `hqdn3d` filter absent from the pinned LGPL FFmpeg build.
/// [strength] is the nlmeans `s` value (1..30); 0 = no-op.
/// Shader preview marks it unsupported like [BlurNode].
class DenoiseNode extends EffectNode {
  const DenoiseNode({this.strength = 0});

  final double strength;

  @override
  String get type => 'denoise';

  @override
  Map<String, Object?> toJson() => {'type': type, 'strength': strength};

  factory DenoiseNode.fromJson(Map<String, Object?> json) =>
      DenoiseNode(strength: _optDouble(json, 'strength', 0));
}

/// Animated effect parameters (keyframe-depth slice): blur sigma,
/// denoise strength, colour-grade brightness/contrast/saturation
/// sliders and the effect-stack opacity, each optionally keyframed
/// over clip-local timeline seconds (tongcut_motion tracks, same
/// easings as transform keyframes). A present track overrides the
/// static value for that parameter at every time; untracked
/// parameters hold their static value, so one node carries the
/// clip's whole effect stack (the app strips the tracked static
/// values out of the grade/blur/denoise nodes when it builds this).
///
/// Compilation (compiler.dart `effectKeyframeChains`, shared with
/// the overlay planner): brightness/contrast compile to a per-frame
/// `geq` expression and saturation to a `hue` expression — exact
/// per frame, the same math the static chain approximates.
/// Blur/denoise have no per-frame FFmpeg parameter, so they compile
/// to a split/blend: the effected branch runs `gblur`/`nlmeans` at
/// the track's maximum and blends over the original with alpha
/// `value(t)/max * effectOpacity(t)` — endpoints exact (0 = sharp,
/// max = full effect), intermediate frames a labelled blend
/// approximation of a true intermediate sigma/strength. The GPU
/// shader cannot carry the node, so preview routes to the labelled
/// FFmpeg graph still compiling this identical fragment
/// (preview = export).
class EffectKeyframesNode extends EffectNode {
  const EffectKeyframesNode({
    this.blurTrack,
    this.denoiseTrack,
    this.brightnessTrack,
    this.contrastTrack,
    this.saturationTrack,
    this.effectOpacityTrack,
    this.staticBlur = 0,
    this.staticDenoise = 0,
    this.staticBrightness = 0,
    this.staticContrast = 0,
    this.staticSaturation = 0,
    this.staticEffectOpacity = 1,
  });

  final motion.KeyframeTrack? blurTrack;
  final motion.KeyframeTrack? denoiseTrack;
  final motion.KeyframeTrack? brightnessTrack;
  final motion.KeyframeTrack? contrastTrack;
  final motion.KeyframeTrack? saturationTrack;
  final motion.KeyframeTrack? effectOpacityTrack;

  /// Static fallbacks for untracked parameters (blur sigma px,
  /// denoise strength, grade sliders -100..100, opacity 0..1).
  final double staticBlur;
  final double staticDenoise;
  final double staticBrightness;
  final double staticContrast;
  final double staticSaturation;
  final double staticEffectOpacity;

  bool get hasTracks =>
      blurTrack != null ||
      denoiseTrack != null ||
      brightnessTrack != null ||
      contrastTrack != null ||
      saturationTrack != null ||
      effectOpacityTrack != null;

  bool get isIdentity =>
      !hasTracks &&
      staticBlur <= 0 &&
      staticDenoise <= 0 &&
      staticBrightness == 0 &&
      staticContrast == 0 &&
      staticSaturation == 0;

  /// Resolved parameter values at clip-local [seconds].
  ({
    double blur,
    double denoise,
    double brightness,
    double contrast,
    double saturation,
    double effectOpacity,
  }) evaluateAt(double seconds) => (
        blur: (blurTrack?.evaluate(seconds) ?? staticBlur).clamp(0.0, 50.0),
        denoise: (denoiseTrack?.evaluate(seconds) ?? staticDenoise).clamp(
          0.0,
          30.0,
        ),
        brightness: (brightnessTrack?.evaluate(seconds) ?? staticBrightness)
            .clamp(-100.0, 100.0),
        contrast: (contrastTrack?.evaluate(seconds) ?? staticContrast).clamp(
          -100.0,
          100.0,
        ),
        saturation: (saturationTrack?.evaluate(seconds) ?? staticSaturation)
            .clamp(-100.0, 100.0),
        effectOpacity:
            (effectOpacityTrack?.evaluate(seconds) ?? staticEffectOpacity)
                .clamp(
          0.0,
          1.0,
        ),
      );

  @override
  String get type => 'effectKeyframes';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        if (blurTrack != null) 'blurTrack': blurTrack!.toJson(),
        if (denoiseTrack != null) 'denoiseTrack': denoiseTrack!.toJson(),
        if (brightnessTrack != null)
          'brightnessTrack': brightnessTrack!.toJson(),
        if (contrastTrack != null) 'contrastTrack': contrastTrack!.toJson(),
        if (saturationTrack != null)
          'saturationTrack': saturationTrack!.toJson(),
        if (effectOpacityTrack != null)
          'effectOpacityTrack': effectOpacityTrack!.toJson(),
        'staticBlur': staticBlur,
        'staticDenoise': staticDenoise,
        'staticBrightness': staticBrightness,
        'staticContrast': staticContrast,
        'staticSaturation': staticSaturation,
        'staticEffectOpacity': staticEffectOpacity,
      };

  factory EffectKeyframesNode.fromJson(Map<String, Object?> json) {
    motion.KeyframeTrack? track(String key) {
      final raw = json[key];
      if (raw == null) return null;
      if (raw is! List) {
        throw FormatException('effectKeyframes.$key must be a list');
      }
      return motion.KeyframeTrack.fromJson(raw);
    }

    return EffectKeyframesNode(
      blurTrack: track('blurTrack'),
      denoiseTrack: track('denoiseTrack'),
      brightnessTrack: track('brightnessTrack'),
      contrastTrack: track('contrastTrack'),
      saturationTrack: track('saturationTrack'),
      effectOpacityTrack: track('effectOpacityTrack'),
      staticBlur: _optDouble(json, 'staticBlur', 0),
      staticDenoise: _optDouble(json, 'staticDenoise', 0),
      staticBrightness: _optDouble(json, 'staticBrightness', 0),
      staticContrast: _optDouble(json, 'staticContrast', 0),
      staticSaturation: _optDouble(json, 'staticSaturation', 0),
      staticEffectOpacity: _optDouble(json, 'staticEffectOpacity', 1),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is EffectKeyframesNode &&
      other.blurTrack == blurTrack &&
      other.denoiseTrack == denoiseTrack &&
      other.brightnessTrack == brightnessTrack &&
      other.contrastTrack == contrastTrack &&
      other.saturationTrack == saturationTrack &&
      other.effectOpacityTrack == effectOpacityTrack &&
      other.staticBlur == staticBlur &&
      other.staticDenoise == staticDenoise &&
      other.staticBrightness == staticBrightness &&
      other.staticContrast == staticContrast &&
      other.staticSaturation == staticSaturation &&
      other.staticEffectOpacity == staticEffectOpacity;

  @override
  int get hashCode => Object.hash(
        blurTrack,
        denoiseTrack,
        brightnessTrack,
        contrastTrack,
        saturationTrack,
        effectOpacityTrack,
        staticBlur,
        staticDenoise,
        staticBrightness,
        staticContrast,
        staticSaturation,
        staticEffectOpacity,
      );
}

/// Text overlay PLACEHOLDER (S7 scope).
///
/// The node, its geometry and its export compilation (FFmpeg `drawtext`)
/// are real, so text is present in export and in the parity evidence.
/// Final text shaping/rasterization (fonts, Punjabi shaping, styles,
/// animation) is S9's text engine; the platform GPU preview must not
/// claim pixel-identical text until then. Validation always emits a
/// warning saying so — the placeholder status is never hidden.
class TextOverlayNode extends EffectNode {
  const TextOverlayNode({
    required this.text,
    this.x = 0.05,
    this.y = 0.85,
    this.fontSizeFraction = 0.05,
    this.colorArgb = 0xFFFFFFFF,
    this.fontFile,
  });

  /// Single-line text (newlines are a validation error for now).
  final String text;

  /// Top-left anchor as fractions of the frame it is drawn on.
  final double x;
  final double y;

  /// Font size as a fraction of frame height, so preview and export
  /// text scale with the target instead of being fixed pixels.
  final double fontSizeFraction;

  final int colorArgb;

  /// Font file for `drawtext`; null lets FFmpeg/fontconfig pick a
  /// default, which validation warns is not reproducible across hosts.
  final String? fontFile;

  @override
  String get type => 'textOverlay';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'text': text,
        'x': x,
        'y': y,
        'fontSizeFraction': fontSizeFraction,
        'colorArgb': colorArgb,
        'fontFile': fontFile,
      };

  factory TextOverlayNode.fromJson(Map<String, Object?> json) =>
      TextOverlayNode(
        text: _reqString(json, 'text'),
        x: _optDouble(json, 'x', 0.05),
        y: _optDouble(json, 'y', 0.85),
        fontSizeFraction: _optDouble(json, 'fontSizeFraction', 0.05),
        colorArgb: _optInt(json, 'colorArgb', 0xFFFFFFFF),
        fontFile: _optString(json, 'fontFile'),
      );
}

/// Audio volume + fades for the source clip's audio. At most one per
/// graph. Fades are clip-local: fade-in starts at 0, fade-out ends at
/// the clip duration.
class AudioNode extends EffectNode {
  const AudioNode({
    this.volume = 1.0,
    this.fadeIn = Duration.zero,
    this.fadeOut = Duration.zero,
  });

  /// Linear gain, 0..4 (1 = unchanged, 0 = mute).
  final double volume;
  final Duration fadeIn;
  final Duration fadeOut;

  bool get isIdentity =>
      volume == 1.0 && fadeIn == Duration.zero && fadeOut == Duration.zero;

  @override
  String get type => 'audio';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'volume': volume,
        'fadeInMs': fadeIn.inMilliseconds,
        'fadeOutMs': fadeOut.inMilliseconds,
      };

  factory AudioNode.fromJson(Map<String, Object?> json) => AudioNode(
        volume: _optDouble(json, 'volume', 1),
        fadeIn: Duration(milliseconds: _optInt(json, 'fadeInMs', 0)),
        fadeOut: Duration(milliseconds: _optInt(json, 'fadeOutMs', 0)),
      );
}

/// One source clip + ordered effect nodes + output canvas.
///
/// Video nodes apply in list order (sequential semantics): a colour
/// node after the transform recolours the composited canvas including
/// background; text drawn before the transform is scaled/rotated with
/// the clip, text after it is not. The [AudioNode] may sit anywhere in
/// the list; it is extracted to the audio chain.
class RenderGraph {
  RenderGraph({
    required this.source,
    required this.canvas,
    Iterable<EffectNode> nodes = const [],
  }) : nodes = List.unmodifiable(nodes);

  final SourceClip source;
  final RenderCanvas canvas;
  final List<EffectNode> nodes;

  Iterable<T> nodesOfType<T extends EffectNode>() => nodes.whereType<T>();

  Map<String, Object?> toJson() => {
        'version': 1,
        'source': source.toJson(),
        'canvas': canvas.toJson(),
        'nodes': [for (final node in nodes) node.toJson()],
      };

  factory RenderGraph.fromJson(Map<String, Object?> json) {
    final version = _optInt(json, 'version', 1);
    if (version != 1) {
      throw FormatException('Unsupported render graph version: $version');
    }
    final source = json['source'];
    final canvas = json['canvas'];
    final nodes = json['nodes'];
    if (source is! Map<String, Object?>) {
      throw const FormatException('Render graph "source" must be an object');
    }
    if (canvas is! Map<String, Object?>) {
      throw const FormatException('Render graph "canvas" must be an object');
    }
    if (nodes is! List) {
      throw const FormatException('Render graph "nodes" must be a list');
    }
    return RenderGraph(
      source: SourceClip.fromJson(source),
      canvas: RenderCanvas.fromJson(canvas),
      nodes: [
        for (final node in nodes)
          if (node is Map<String, Object?>)
            EffectNode.fromJson(node)
          else
            throw const FormatException('Effect node must be an object'),
      ],
    );
  }

  /// Canonical JSON (fixed key order by construction). Two graphs with
  /// the same canonical JSON are the same graph for render purposes.
  String get canonicalJson => jsonEncode(toJson());

  /// Stable 64-bit FNV-1a hash of [canonicalJson], 16 hex chars.
  /// Preview and export descriptors carry this so a parity check can
  /// prove both were compiled from the identical graph.
  String get graphHash {
    var hash = 0xcbf29ce484222325;
    for (final byte in utf8.encode(canonicalJson)) {
      hash ^= byte;
      hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    // Dart ints are signed 64-bit; render the two 32-bit halves so the
    // hex form is always the unsigned value, never "-...".
    final hi = (hash >> 32) & 0xFFFFFFFF;
    final lo = hash & 0xFFFFFFFF;
    return hi.toRadixString(16).padLeft(8, '0') +
        lo.toRadixString(16).padLeft(8, '0');
  }
}

// --- JSON field helpers: honest FormatExceptions, never silent casts. ---

String _reqString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is String) return value;
  throw FormatException('Field "$key" must be a string, got: $value');
}

String? _optString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null || value is String) return value as String?;
  throw FormatException('Field "$key" must be a string or null, got: $value');
}

int _reqInt(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is int) return value;
  throw FormatException('Field "$key" must be an int, got: $value');
}

int _optInt(Map<String, Object?> json, String key, int fallback) {
  final value = json[key];
  if (value == null) return fallback;
  if (value is int) return value;
  throw FormatException('Field "$key" must be an int, got: $value');
}

double _reqDouble(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is num) return value.toDouble();
  throw FormatException('Field "$key" must be a number, got: $value');
}

double _optDouble(Map<String, Object?> json, String key, double fallback) {
  final value = json[key];
  if (value == null) return fallback;
  if (value is num) return value.toDouble();
  throw FormatException('Field "$key" must be a number, got: $value');
}

bool _optBool(Map<String, Object?> json, String key, bool fallback) {
  final value = json[key];
  if (value == null) return fallback;
  if (value is bool) return value;
  throw FormatException('Field "$key" must be a bool, got: $value');
}
