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

  Map<String, Object?> toJson() => {
    'inputPath': inputPath,
    'width': width,
    'height': height,
    'durationMs': duration.inMilliseconds,
    'sourceInMs': sourceIn.inMilliseconds,
    'hasAudio': hasAudio,
    'fps': fps,
  };

  factory SourceClip.fromJson(Map<String, Object?> json) => SourceClip(
    inputPath: _reqString(json, 'inputPath'),
    width: _reqInt(json, 'width'),
    height: _reqInt(json, 'height'),
    duration: Duration(milliseconds: _reqInt(json, 'durationMs')),
    sourceIn: Duration(milliseconds: _optInt(json, 'sourceInMs', 0)),
    hasAudio: _optBool(json, 'hasAudio', true),
    fps: _optDouble(json, 'fps', 30),
  );
}

/// Output canvas the clip is composited onto (export pixel size).
class RenderCanvas {
  const RenderCanvas({
    required this.width,
    required this.height,
    this.backgroundColorArgb = 0xFF000000,
  });

  final int width;
  final int height;

  /// ARGB background shown around a scaled/rotated/transparent clip.
  final int backgroundColorArgb;

  Map<String, Object?> toJson() => {
    'width': width,
    'height': height,
    'backgroundColorArgb': backgroundColorArgb,
  };

  factory RenderCanvas.fromJson(Map<String, Object?> json) => RenderCanvas(
    width: _reqInt(json, 'width'),
    height: _reqInt(json, 'height'),
    backgroundColorArgb: _optInt(json, 'backgroundColorArgb', 0xFF000000),
  );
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
      'blur' => BlurNode.fromJson(json),
      'denoise' => DenoiseNode.fromJson(json),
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
