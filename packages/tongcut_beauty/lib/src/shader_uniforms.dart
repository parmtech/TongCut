/// Shader-uniform mapping design (S15).
///
/// This is the contract between the Dart model and the future GPU passes.
/// No shader code lives here and no GPU work is run by this package
/// (NOT RUN: real shaders / device real-time proof). The platform layer
/// implements passes in [BeautyPass] order, reading exactly these
/// uniforms; renaming a uniform is a breaking change for that layer.
///
/// Landmark delivery design: the 468 points are uploaded per frame as a
/// `468 x 1` RGBA float data texture (`uLandmarks`, texel i =
/// x, y, z, confidence) rather than 468 individual uniforms, so reshape
/// and makeup passes can sample region points in-shader. Scalar/vector
/// settings travel in one std140 uniform block; [uniformBlockLayout]
/// computes its layout so Dart and GLSL/Metal agree byte for byte.
library;

import 'beauty_params.dart';
import 'landmarks.dart';

/// GPU passes, in execution order. A pass whose driving strengths are
/// all zero may be skipped by the platform layer.
enum BeautyPass {
  /// Mesh warp: face/body reshape from landmarks.
  reshape,

  /// Frequency-separation style skin retouch, blemish, dark circles.
  skin,

  /// Teeth whitening and eye brightening (region-masked).
  detail,

  /// Lipstick, blush, eyeshadow, eyeliner, brows, lashes, lenses.
  makeup,

  /// Hair segmentation tint.
  hair,

  /// Portrait-light relighting gradient.
  portraitLight,

  /// Before/after mix and final composite.
  composite,
}

/// GLSL-style uniform value kinds used by the beauty passes.
enum UniformKind { float_, vec2, vec3, vec4, int_, bool_ }

extension UniformKindSize on UniformKind {
  /// Component count (bool/int occupy one slot in the block layout).
  int get components => switch (this) {
        UniformKind.float_ || UniformKind.int_ || UniformKind.bool_ => 1,
        UniformKind.vec2 => 2,
        UniformKind.vec3 => 3,
        UniformKind.vec4 => 4,
      };

  /// std140 alignment in bytes.
  int get alignmentBytes => switch (this) {
        UniformKind.float_ || UniformKind.int_ || UniformKind.bool_ => 4,
        UniformKind.vec2 => 8,
        UniformKind.vec3 || UniformKind.vec4 => 16,
      };

  int get sizeBytes => components * 4;
}

/// One named uniform value ready to upload.
class ShaderUniform {
  const ShaderUniform(this.name, this.kind, this.values);

  final String name;
  final UniformKind kind;

  /// Float components; ints/bools are carried as 0.0/1.0-style values
  /// and converted by the platform layer per [kind].
  final List<double> values;

  @override
  String toString() => 'ShaderUniform($name, $kind, $values)';
}

/// Uniform name for a parameter's normalised strength, e.g.
/// `uSkinSmooth`. Kept in one place so model and shaders cannot drift.
String strengthUniformName(BeautyParameter param) =>
    'u${param.name[0].toUpperCase()}${param.name.substring(1)}';

/// Colour uniform name for a slot, e.g. `uLipstickColour`.
String colourUniformName(BeautyColourSlot slot) =>
    'u${slot.name[0].toUpperCase()}${slot.name.substring(1)}Colour';

/// Which pass a parameter primarily drives (for pass skipping).
BeautyPass passFor(BeautyParameter param) => switch (param.category) {
      BeautyCategory.faceReshape ||
      BeautyCategory.bodyReshape =>
        BeautyPass.reshape,
      BeautyCategory.skin => switch (param) {
          BeautyParameter.teethWhitening ||
          BeautyParameter.eyeBrightening =>
            BeautyPass.detail,
          _ => BeautyPass.skin,
        },
      BeautyCategory.makeup => BeautyPass.makeup,
      BeautyCategory.hair => BeautyPass.hair,
      BeautyCategory.portraitLight => BeautyPass.portraitLight,
    };

/// Passes that actually need to run for [settings]. Composite always
/// runs (it also applies the before/after mix).
Set<BeautyPass> activePasses(BeautySettings settings) {
  final passes = <BeautyPass>{BeautyPass.composite};
  for (final param in settings.activeParameters) {
    passes.add(passFor(param));
  }
  return passes;
}

/// Build the full uniform list for one frame.
///
/// [beforeAfterMix] is 0.0 = fully original, 1.0 = fully edited (see
/// `before_after.dart`). [face] may be null (no face detected): reshape
/// and makeup passes then receive `uFacePresent = 0` and must no-op,
/// while skin/portrait-light may still run frame-wide if the platform
/// layer chooses. Landmark points themselves travel via the data
/// texture described in the library doc, not as uniforms; only the
/// face box and confidence are uniforms.
List<ShaderUniform> buildBeautyUniforms(
  BeautySettings settings, {
  FaceLandmarkSet? face,
  double beforeAfterMix = 1.0,
  double timeSeconds = 0,
}) {
  if (beforeAfterMix.isNaN || beforeAfterMix < 0 || beforeAfterMix > 1) {
    throw ArgumentError.value(
        beforeAfterMix, 'beforeAfterMix', 'must be 0.0..1.0');
  }
  final uniforms = <ShaderUniform>[
    for (final param in BeautyParameter.values)
      ShaderUniform(strengthUniformName(param), UniformKind.float_,
          <double>[settings.normalised(param)]),
    for (final slot in BeautyColourSlot.values)
      ShaderUniform(
        colourUniformName(slot),
        UniformKind.vec4,
        settings.colourOf(slot)?.normalised ?? const <double>[0, 0, 0, 0],
      ),
    ShaderUniform('uPortraitLightStyle', UniformKind.int_,
        <double>[settings.portraitLightStyle.index.toDouble()]),
    ShaderUniform('uBlushStyle', UniformKind.int_,
        <double>[settings.blushStyle.index.toDouble()]),
    ShaderUniform('uLensStyle', UniformKind.int_,
        <double>[settings.lensStyle.index.toDouble()]),
    ShaderUniform(
        'uFacePresent', UniformKind.bool_, <double>[face == null ? 0 : 1]),
    ShaderUniform(
        'uFaceConfidence', UniformKind.float_, <double>[face?.confidence ?? 0]),
    ShaderUniform(
      'uFaceBox',
      UniformKind.vec4,
      face == null
          ? const <double>[0, 0, 0, 0]
          : <double>[
              face.boundingBox.left,
              face.boundingBox.top,
              face.boundingBox.right,
              face.boundingBox.bottom,
            ],
    ),
    ShaderUniform(
        'uBeforeAfterMix', UniformKind.float_, <double>[beforeAfterMix]),
    ShaderUniform('uTimeSeconds', UniformKind.float_, <double>[timeSeconds]),
  ];
  return List<ShaderUniform>.unmodifiable(uniforms);
}

/// One entry of the std140 uniform-block layout.
class UniformBlockEntry {
  const UniformBlockEntry(this.name, this.kind, this.offsetBytes);

  final String name;
  final UniformKind kind;
  final int offsetBytes;

  @override
  String toString() => '$name@$offsetBytes';
}

/// std140 layout for [uniforms] in order, plus total block size rounded
/// up to 16 bytes. The platform layer allocates exactly this block.
({List<UniformBlockEntry> entries, int totalBytes}) uniformBlockLayout(
    List<ShaderUniform> uniforms) {
  final entries = <UniformBlockEntry>[];
  var offset = 0;
  for (final uniform in uniforms) {
    final alignment = uniform.kind.alignmentBytes;
    // std140: a vec3 never straddles a 16-byte boundary; aligning every
    // member to its alignment (vec3 -> 16) already guarantees that.
    offset = ((offset + alignment - 1) ~/ alignment) * alignment;
    entries.add(UniformBlockEntry(uniform.name, uniform.kind, offset));
    offset += uniform.kind.sizeBytes;
  }
  final total = ((offset + 15) ~/ 16) * 16;
  return (entries: entries, totalBytes: total);
}

/// Design constants for the landmark data texture.
class LandmarkTextureSpec {
  const LandmarkTextureSpec();

  int get width => faceLandmarkCount;
  int get height => 1;

  /// Texel layout: x, y, z, confidence (RGBA float).
  String get texelLayout => 'x,y,z,confidence';

  String get samplerName => 'uLandmarks';
}

const LandmarkTextureSpec landmarkTextureSpec = LandmarkTextureSpec();
