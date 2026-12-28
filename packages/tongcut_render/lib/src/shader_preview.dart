/// GPU shader preview (integration slice I2): the same [RenderGraph]
/// that compiles to the export FFmpeg filtergraph, rendered live by a
/// Flutter fragment shader so preview = export graph for filters,
/// colour and transforms (blueprint §2 principle 1, §3 preview row).
///
/// How parity is constructed, not hoped for:
/// 1. One IR. [buildGpuPreviewProgram] consumes the identical
///    [RenderGraph] as `compileGraph` (export) and
///    `buildPreviewDescriptor` (FFmpeg proxy). [GpuPreviewProgram]
///    carries the same `graphHash`.
/// 2. One fixed shader ([gpuShaderSource], shipped in the app as
///    `shaders/tongcut_preview.frag`). Every graph parameter — crop,
///    transform geometry, background, and each colour/filter stage in
///    graph order — is a uniform computed here in Dart. Changing a
///    slider changes uniform floats only; the shader never recompiles
///    and there is no second, hand-maintained effect implementation.
/// 3. Colour math mirrors the LGPL FFmpeg filters the export
///    compiler emits (J1; the GPL `eq` filter is absent from the
///    pinned LGPL build): brightness is an additive RGB shift
///    (`colorbalance` with equal values, measured uniform shift
///    `0.698 * value` on FFmpeg 9.1 raw RGB frames), contrast is
///    `0.5 + (v - 0.5) * c` per RGB channel (`curves` master line),
///    and saturation/hue scale+rotate the BT.601 chroma vector
///    (`hue` filter). Residual differences (FFmpeg LUT rounding,
///    curves pchip corner rounding, decoder YUV->RGB conversion on
///    device) are measured by the parity tool, not claimed away.
/// 4. [renderCpuReference] is a pure-Dart implementation of the
///    identical math (same stage list, same geometry, same formulas)
///    so golden/frame tests run headless in CI. It is also the
///    honest fallback when the GPU path is unavailable: the fallback
///    shows the same graph rendered on CPU, never the unfiltered
///    clip. When neither path can honour the graph, the result is an
///    explicit unsupported state with reasons — see
///    [decideGpuFallback].
///
/// Sequential semantics match the export compiler: colour stages
/// before the transform recolour the clip only; stages after it
/// recolour the composited canvas including background. With no
/// transform node every stage is pre-composite (the compiler pads
/// with background at the end, after all colour).
///
/// Shader-preview parity slice: the fixed shader also carries
/// per-clip Gaussian blur (13x13 taps, step sigma/2), mask shapes
/// (linear/circle/rect SDF alpha, identical math to the export
/// `geq` expression, evaluated in canvas coordinates like the
/// base-clip export post chain), chroma key without despill
/// (RGB-distance alpha fitted to FFmpeg `chromakey`), range-effect
/// blur/preset, and grade vignette (`cos^4(angle * d/corner)`,
/// fitted to FFmpeg `vignette`) + sharpen (luma unsharp against a
/// sigma=1 Gaussian). Measured CPU-reference (= shader math) vs
/// FFmpeg export diffs on synthetic frames are recorded in
/// docs/PREVIEW_PARITY.md with the stated tolerance; the parity
/// tool re-measures them.
///
/// Honest limits (unsupported -> labelled FFmpeg graph-still
/// fallback in the app, never silently dropped or faked):
/// - Denoise (`nlmeans`), chroma despill, and grade grain
///   (temporal `noise` pattern a still shader cannot reproduce).
/// - Canvas blur/image backgrounds (the graph still renders the
///   identical export graph exactly; a shader approximation would
///   be worse parity, so it is deliberately not used).
/// - Text overlay nodes: final text shaping/rasterization is the S9
///   text engine; the shader does not draw text.
/// - More than [maxGpuColourStages] colour/filter stages.
/// - Crop after transform: the export compiler's geometry for that
///   ordering crops the composited canvas with source fractions,
///   which the shader sampling model does not reproduce.
/// - Audio nodes do not affect the picture; they are reported in
///   warnings so nobody thinks preview audio is proven here.
///
/// NOT RUN: real GPU/device execution. Shader compilation is proven
/// by the app build (impellerc compiles the asset shader for every
/// platform target in CI) and by headless tests; on-device frame
/// parity against export still needs the device matrix.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:tongcut_colour/tongcut_colour.dart' as colour;

import 'ir.dart';
import 'validation.dart';

/// Maximum colour/filter stages the fixed shader carries as uniforms.
const int maxGpuColourStages = 8;

/// Asset path of the shader inside the Flutter app. The file content
/// must equal [gpuShaderSource] (asserted by an app test).
const String gpuShaderAssetPath = 'shaders/tongcut_preview.frag';

/// The one fixed fragment shader. Uniform declaration order defines
/// the float-slot order of [GpuPreviewProgram.uniformFloatsForSize];
/// [validateShaderSource] checks the two stay in sync.
///
/// Flutter fragment-shader dialect: `#version 460 core` +
/// `flutter/runtime_effect.glsl`, `FlutterFragCoord()` in device
/// pixels with a top-left origin, sampler UVs in image space
/// (0,0 = top-left of the source frame).
const String gpuShaderSource = '''
#version 460 core
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform vec2 uTextureSize;
uniform vec4 uBackground;
uniform vec4 uCrop;
uniform vec4 uGeometry;
uniform vec4 uControl;
uniform vec2 uOffset;
uniform vec4 uFrame;
uniform vec4 uStage0A;
uniform vec4 uStage0B;
uniform vec4 uStage1A;
uniform vec4 uStage1B;
uniform vec4 uStage2A;
uniform vec4 uStage2B;
uniform vec4 uStage3A;
uniform vec4 uStage3B;
uniform vec4 uStage4A;
uniform vec4 uStage4B;
uniform vec4 uStage5A;
uniform vec4 uStage5B;
uniform vec4 uStage6A;
uniform vec4 uStage6B;
uniform vec4 uStage7A;
uniform vec4 uStage7B;
uniform vec4 uSpatial;
uniform vec4 uMaskA;
uniform vec4 uMaskB;
uniform vec4 uMaskC;
uniform vec4 uChromaA;
uniform vec4 uChromaB;
uniform sampler2D uTexture;

layout(location = 0) out vec4 fragColor;

// One colour/filter stage. a = (brightness, contrast, saturation,
// hueRadians); b = (hueSaturation, lumaOn, chromaOn, hueOn).
// Mirrors the LGPL export chain colorbalance -> curves -> hue:
// brightness adds to RGB, contrast scales RGB around 0.5, then
// saturation/hue scale+rotate the BT.601 chroma vector around 128.
// Identity components are skipped by the enable flags, exactly as
// the export compiler emits no filter for them.
vec3 applyStage(vec3 rgb, vec4 a, vec4 b) {
  if (b.y < 0.5 && b.z < 0.5 && b.w < 0.5) {
    return rgb;
  }
  if (b.y > 0.5) {
    rgb = clamp(rgb + a.x, 0.0, 1.0);
    rgb = clamp(0.5 + (rgb - 0.5) * a.y, 0.0, 1.0);
  }
  if (b.z > 0.5 || b.w > 0.5) {
    float y = 16.0 / 255.0 +
        (219.0 / 255.0) * (0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b);
    float cb = 128.0 / 255.0 +
        (224.0 / 255.0) *
            (-0.168736 * rgb.r - 0.331264 * rgb.g + 0.5 * rgb.b);
    float cr = 128.0 / 255.0 +
        (224.0 / 255.0) *
            (0.5 * rgb.r - 0.418688 * rgb.g - 0.081312 * rgb.b);
    float chromaScale = (b.z > 0.5 ? a.z : 1.0) * (b.w > 0.5 ? b.x : 1.0);
    float c = cos(a.w);
    float sn = sin(a.w);
    float u = cb - 128.0 / 255.0;
    float v = cr - 128.0 / 255.0;
    cb = 128.0 / 255.0 + chromaScale * (c * u - sn * v);
    cr = 128.0 / 255.0 + chromaScale * (sn * u + c * v);
    float yy = (y - 16.0 / 255.0) * (255.0 / 219.0);
    float uu = (cb - 128.0 / 255.0) * (255.0 / 224.0);
    float vv = (cr - 128.0 / 255.0) * (255.0 / 224.0);
    rgb = clamp(
        vec3(yy + 1.402 * vv, yy - 0.344136 * uu - 0.714136 * vv,
            yy + 1.772 * uu),
        0.0, 1.0);
  }
  return rgb;
}

vec3 applyStages(vec3 rgb, float fromStage, float toStage) {
  if (fromStage <= 0.0 && 0.0 < toStage) {
    rgb = applyStage(rgb, uStage0A, uStage0B);
  }
  if (fromStage <= 1.0 && 1.0 < toStage) {
    rgb = applyStage(rgb, uStage1A, uStage1B);
  }
  if (fromStage <= 2.0 && 2.0 < toStage) {
    rgb = applyStage(rgb, uStage2A, uStage2B);
  }
  if (fromStage <= 3.0 && 3.0 < toStage) {
    rgb = applyStage(rgb, uStage3A, uStage3B);
  }
  if (fromStage <= 4.0 && 4.0 < toStage) {
    rgb = applyStage(rgb, uStage4A, uStage4B);
  }
  if (fromStage <= 5.0 && 5.0 < toStage) {
    rgb = applyStage(rgb, uStage5A, uStage5B);
  }
  if (fromStage <= 6.0 && 6.0 < toStage) {
    rgb = applyStage(rgb, uStage6A, uStage6B);
  }
  if (fromStage <= 7.0 && 7.0 < toStage) {
    rgb = applyStage(rgb, uStage7A, uStage7B);
  }
  return rgb;
}

// Staged clip colour at a texture coordinate: pre-transform
// colour stages over the sampled texel, as in main().
vec3 stagedColour(vec2 sampleUv, float preStages) {
  return applyStages(texture(uTexture, sampleUv).rgb, 0.0, preStages);
}

// Gaussian blur of the staged clip colour: 13x13 taps at step
// sigma/2 (radius 3 sigma), weights exp(-(i*i+j*j)/8), clamped
// inside the crop rect. Approximates FFmpeg gblur; measured
// mean abs diff vs export is in docs/PREVIEW_PARITY.md.
// uSpatial.x is sigma in texture pixels (per-clip blur and
// range blur combined in quadrature by the Dart side).
vec3 gaussianStaged(vec2 sampleUv, float sigma, float preStages) {
  if (sigma <= 0.01) {
    return stagedColour(sampleUv, preStages);
  }
  vec2 stepUv = (sigma * 0.5) / uTextureSize;
  vec2 inset = 0.5 / uTextureSize;
  vec2 lo = uCrop.xy + inset;
  vec2 hi = uCrop.xy + uCrop.zw - inset;
  vec3 sum = vec3(0.0);
  float weightSum = 0.0;
  for (int j = -6; j <= 6; j++) {
    for (int i = -6; i <= 6; i++) {
      float w = exp(-float(i * i + j * j) / 8.0);
      vec2 tapUv = clamp(
          sampleUv + vec2(float(i), float(j)) * stepUv, lo, hi);
      sum += w * stagedColour(tapUv, preStages);
      weightSum += w;
    }
  }
  return sum / weightSum;
}

float luma601(vec3 rgb) {
  return 0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b;
}

// Mask alpha at canvas uv. uMaskA = (type, feather, invert,
// angleRadians); type 1=linear, 2=circle, 3=rect. uMaskB =
// (centreX, centreY, p1, p2): linear p1=position, circle
// p=radii, rect p=(width, height). uMaskC.x = corner radius.
// Signed-distance + smoothstep feather identical to
// tongcut_colour Mask.evaluateAlpha / the export geq alpha.
float maskAlpha(vec2 uv) {
  float type = uMaskA.x;
  if (type < 0.5) {
    return 1.0;
  }
  float dist;
  if (type < 1.5) {
    vec2 dir = vec2(cos(uMaskA.w), sin(uMaskA.w));
    dist = dot(uv - 0.5, dir) - (uMaskB.z - 0.5);
  } else {
    float c = cos(-uMaskA.w);
    float sn = sin(-uMaskA.w);
    vec2 d = uv - uMaskB.xy;
    vec2 local = vec2(d.x * c - d.y * sn, d.x * sn + d.y * c);
    if (type < 2.5) {
      float normalised = length(local / uMaskB.zw);
      dist = (normalised - 1.0) * min(uMaskB.z, uMaskB.w);
    } else {
      vec2 q = abs(local) - (uMaskB.zw * 0.5 - uMaskC.x);
      float outside = length(max(q, vec2(0.0)));
      float inside = min(max(q.x, q.y), 0.0);
      dist = outside + inside - uMaskC.x;
    }
  }
  float alpha;
  if (uMaskA.y <= 0.0) {
    alpha = dist <= 0.0 ? 1.0 : 0.0;
  } else {
    float t = clamp(0.5 - dist / uMaskA.y, 0.0, 1.0);
    alpha = t * t * (3.0 - 2.0 * t);
  }
  return uMaskA.z > 0.5 ? 1.0 - alpha : alpha;
}

// Chroma-key alpha (no despill; despill graphs take the
// labelled FFmpeg graph-still fallback). uChromaA = (keyRgb,
// similarity), uChromaB = (blend, enabled, 0, 0). Distance is
// RGB euclidean x 0.45, fitted to FFmpeg chromakey alpha on a
// synthetic gradient (docs/PREVIEW_PARITY.md).
float chromaAlpha(vec3 rgb) {
  if (uChromaB.y < 0.5) {
    return 1.0;
  }
  float d = distance(rgb, uChromaA.rgb) * 0.45;
  if (uChromaB.x <= 0.0) {
    return d < uChromaA.w ? 0.0 : 1.0;
  }
  return clamp((d - uChromaA.w) / uChromaB.x, 0.0, 1.0);
}

// Grade vignette factor over the displayed clip rect:
// cos^4(angle * pixelDistance/cornerDistance), fitted to
// FFmpeg vignette (mean abs diff < 0.3/255 on testsrc2).
// uSpatial.z is the signed angle (negative = backward/lighten,
// approximated by the reciprocal, capped).
// Vignette in limited-range YUV, like the export filter on
// yuv420p: luma sample scales toward 0, chroma toward 128.
// (An RGB multiply measured mean 7.7/255 vs export on the
// synthetic frame; this model measures under 2/255.)
vec3 applyVignette(vec3 rgb, float f) {
  if (f == 1.0) {
    return rgb;
  }
  float y = 16.0 / 255.0 +
      (219.0 / 255.0) * (0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b);
  float u = 128.0 / 255.0 +
      (224.0 / 255.0) * (-0.168736 * rgb.r - 0.331264 * rgb.g + 0.5 * rgb.b);
  float v = 128.0 / 255.0 +
      (224.0 / 255.0) * (0.5 * rgb.r - 0.418688 * rgb.g - 0.081312 * rgb.b);
  y *= f;
  u = 128.0 / 255.0 + (u - 128.0 / 255.0) * f;
  v = 128.0 / 255.0 + (v - 128.0 / 255.0) * f;
  float yy = (y - 16.0 / 255.0) * (255.0 / 219.0);
  float uu = (u - 128.0 / 255.0) * (255.0 / 224.0);
  float vv = (v - 128.0 / 255.0) * (255.0 / 224.0);
  return clamp(
      vec3(yy + 1.402 * vv, yy - 0.344136 * uu - 0.714136 * vv,
          yy + 1.772 * uu),
      0.0, 1.0);
}

float vignetteFactor(vec2 frameUv) {
  float angle = uSpatial.z;
  if (angle == 0.0) {
    return 1.0;
  }
  vec2 d = (frameUv - 0.5) * uGeometry.xy;
  float corner = length(uGeometry.xy * 0.5);
  float t = corner > 0.0 ? length(d) / corner : 0.0;
  float c = cos(abs(angle) * t);
  float f = c * c * c * c;
  return angle > 0.0 ? f : 1.0 / max(f, 0.05);
}

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  float opacity = uControl.x;
  float preStages = uControl.y;
  float totalStages = uControl.z;
  vec3 background = uBackground.rgb;

  // Inverse-map the canvas pixel (in pixel space, so rotation is
  // not distorted by canvas aspect) into the displayed clip rect.
  // Positive rotationDegrees is clockwise on screen, matching
  // FFmpeg's rotate filter (measured).
  vec2 p = (uv - 0.5 - uOffset) * uSize;
  float cosR = uGeometry.z;
  float sinR = uGeometry.w;
  vec2 q = vec2(p.x * cosR + p.y * sinR, -p.x * sinR + p.y * cosR);
  vec2 frameUv = q / uGeometry.xy + 0.5;

  // Canvas flips (uControl.w packs flip code + frame style x4):
  // export crops, flips, then rotates; inverse-map unrotates
  // first (above), then unflips in frame space.
  float flipCode = mod(uControl.w, 4.0);
  if (flipCode == 1.0 || flipCode == 3.0) {
    frameUv.x = 1.0 - frameUv.x;
  }
  if (flipCode >= 2.0) {
    frameUv.y = 1.0 - frameUv.y;
  }

  vec3 colour = background;
  if (frameUv.x >= 0.0 && frameUv.x <= 1.0 && frameUv.y >= 0.0 &&
      frameUv.y <= 1.0) {
    vec2 sampleUv = uCrop.xy + frameUv * uCrop.zw;
    // Clamp inside the crop rect (half-texel inset) so linear
    // filtering cannot bleed pixels from outside the crop, which
    // export would never show.
    vec2 inset = 0.5 / uTextureSize;
    sampleUv = clamp(sampleUv, uCrop.xy + inset,
        uCrop.xy + uCrop.zw - inset);
    vec4 texel = texture(uTexture, sampleUv);
    vec3 centre = applyStages(texel.rgb, 0.0, preStages);
    // Blur (per-clip gblur / range blur) over staged neighbours;
    // sharpen is luma unsharp against a sigma=1 Gaussian
    // (uSpatial.y amount, uSpatial.w sigma in texture pixels),
    // matching export unsharp lx=5:la=amount:ca=0 in effect.
    vec3 fg = uSpatial.x > 0.01
        ? gaussianStaged(sampleUv, uSpatial.x, preStages)
        : centre;
    if (uSpatial.y != 0.0) {
      vec3 blurred =
          gaussianStaged(sampleUv, max(uSpatial.w, 0.01), preStages);
      float delta = uSpatial.y * (luma601(centre) - luma601(blurred));
      fg = clamp(fg + delta, 0.0, 1.0);
    }
    fg = applyVignette(fg, vignetteFactor(frameUv));
    float alpha = clamp(
        texel.a * opacity * maskAlpha(uv) * chromaAlpha(fg), 0.0, 1.0);
    colour = mix(background, fg, alpha);
  }
  colour = applyStages(colour, preStages, totalStages);

  // Canvas frame border over the composited picture: the same
  // drawbox export applies last (thickness = fraction of the
  // short side; double adds a thinner inner border).
  float frameStyle = floor(uControl.w / 4.0);
  if (frameStyle > 0.5 && uFrame.w > 0.0) {
    vec2 px = FlutterFragCoord().xy;
    float t = max(1.0, floor(uFrame.w * min(uSize.x, uSize.y) + 0.5));
    bool outer = px.x < t || px.y < t || px.x >= uSize.x - t ||
        px.y >= uSize.y - t;
    bool inner = false;
    if (frameStyle > 1.5) {
      float inset = t * 2.0;
      float innerT = max(1.0, floor(t / 2.0));
      inner = px.x >= inset && px.y >= inset &&
          px.x < uSize.x - inset && px.y < uSize.y - inset &&
          (px.x < inset + innerT || px.y < inset + innerT ||
              px.x >= uSize.x - inset - innerT ||
              px.y >= uSize.y - inset - innerT);
    }
    if (outer || inner) {
      colour = uFrame.rgb;
    }
  }
  fragColor = vec4(colour, 1.0);
}
''';

/// One resolved colour/filter stage, in graph order.
class GpuColourStage {
  const GpuColourStage({
    required this.nodeIndex,
    required this.nodeType,
    required this.params,
    required this.beforeTransform,
    this.grade,
    this.gradeShaderCarried = false,
    this.gradeOpacity = 1,
  });

  /// Index into [RenderGraph.nodes] this stage came from.
  final int nodeIndex;

  /// `colourEq`, `filterPreset` or `colourGrade`.
  final String nodeType;

  /// The full grade for a `colourGrade` stage (N4a), else null.
  /// [params] carries only its basic brightness/contrast/saturation
  /// part, which is all the fixed GPU shader can apply; the CPU
  /// reference applies [grade] in full.
  final ColourGradeNode? grade;

  /// True when [grade]'s only advanced parts are vignette /
  /// sharpness, which the shader carries as spatial uniforms
  /// (see [GpuPreviewProgram.vignetteAngle] / sharpnessAmount).
  /// The CPU reference then applies basic params + the same
  /// spatial math instead of the full grade.
  final bool gradeShaderCarried;

  /// Adjustment-layer opacity 0..1 for a post-transform grade
  /// stage: the CPU reference mixes the graded pixel over the
  /// ungraded composite by this amount, exactly the split/blend
  /// export compiles. 1 for ordinary clip grades.
  final double gradeOpacity;

  /// Resolved parameters (presets already scaled by intensity, the
  /// same values the export compiler feeds to eq/hue).
  final ColourParams params;

  /// True when the stage sits before the transform node (or there is
  /// no transform): it recolours the clip only, not the background.
  final bool beforeTransform;

  /// Whether FFmpeg would emit a brightness/contrast adjustment
  /// (colorbalance and/or curves).
  bool get lumaEnabled => params.brightness != 0 || params.contrast != 1.0;

  /// Whether FFmpeg would emit a saturation adjustment (hue `s`).
  bool get chromaEnabled => params.saturation != 1.0;

  /// Whether FFmpeg would emit a hue filter.
  bool get hueEnabled => !params.hueIsIdentity;

  /// True when the stage changes nothing (compiler emits no filter).
  bool get isIdentity => params.isIdentity;
}

/// Preview-only effect state that export compiles outside the
/// base [RenderGraph]: the base clip's mask / chroma key (export
/// planner post chain on the canvas segment) and the effect-range
/// clip active at the playhead (export timeline-enabled filters
/// over the whole frame). The app passes the identical stored
/// state export reads, so preview and export cannot drift; the
/// shader applies mask in canvas coordinates (export geometry),
/// chroma per pixel, range preset as a post-transform stage and
/// range blur over the clip (background/overlay layers are not
/// range-blurred in preview — labelled in the UI/docs).
/// One adjustment layer active at the playhead: the full grade
/// it carries plus its opacity. Export composites it over every
/// track below it in track order with a split/blend fragment
/// gated to the layer's range; preview applies it as a
/// post-transform CPU grade stage over the base composite
/// (overlay/text layers above the base are not adjustment-graded
/// in the still preview — labelled in the UI/docs, same limit as
/// range effects).
class AdjustmentLayerPreview {
  const AdjustmentLayerPreview({required this.grade, this.opacity = 1});

  final ColourGradeNode grade;
  final double opacity;
}

class ShaderPreviewEffects {
  const ShaderPreviewEffects({
    this.mask,
    this.chromaKey,
    this.rangeBlurSigma = 0,
    this.rangePreset,
    this.rangeDenoise = false,
    this.adjustmentLayers = const [],
    this.adjustmentUnreadable = false,
  });

  final colour.Mask? mask;
  final colour.ChromaKey? chromaKey;

  /// Range-effect `gblur` sigma in export-canvas pixels.
  final double rangeBlurSigma;

  /// Range-effect filter preset applied post-transform.
  final FilterPreset? rangePreset;

  /// Range-effect denoise (`nlmeans`): shader-unsupported, the
  /// app routes to the labelled FFmpeg graph still.
  final bool rangeDenoise;

  /// Adjustment layers active at the playhead, in track order
  /// (bottom first). Disabled / identity / zero-opacity layers
  /// are omitted by the caller, matching export.
  final List<AdjustmentLayerPreview> adjustmentLayers;

  /// An active adjustment layer's stored data is unreadable:
  /// preview must not show the ungraded frame as the result and
  /// export refuses (fail closed, like unreadable grades).
  final bool adjustmentUnreadable;

  bool get isIdentity =>
      mask == null &&
      chromaKey == null &&
      rangeBlurSigma <= 0 &&
      rangePreset == null &&
      !rangeDenoise &&
      adjustmentLayers.isEmpty &&
      !adjustmentUnreadable;
}

/// A graph resolved for GPU preview: uniform values for the fixed
/// shader plus the honest support verdict.
class GpuPreviewProgram {
  const GpuPreviewProgram({
    required this.graphHash,
    required this.unsupportedReasons,
    required this.warnings,
    required this.stages,
    required this.cropLeft,
    required this.cropTop,
    required this.cropWidth,
    required this.cropHeight,
    required this.frameAspect,
    required this.scale,
    required this.rotationDegrees,
    required this.opacity,
    this.offsetX = 0,
    this.offsetY = 0,
    this.flipHorizontal = false,
    this.flipVertical = false,
    this.frameWidthFraction = 0,
    this.frameStyle = CanvasFrameStyle.none,
    this.frameRgb = const [1, 1, 1],
    required this.backgroundRgb,
    required this.sourceWidth,
    required this.sourceHeight,
    this.cpuCanHonour = false,
    this.mask,
    this.chromaKey,
    this.blurSigma = 0,
    this.rangeBlurSigma = 0,
    this.vignetteAngle = 0,
    this.sharpnessAmount = 0,
    this.canvasWidth = 0,
    this.canvasHeight = 0,
  });

  /// Identical to the export compile's hash for the same graph.
  final String graphHash;

  /// Why the GPU shader cannot honour this graph. Empty = supported.
  /// Non-empty means: use the fallback, never show the raw clip.
  final List<String> unsupportedReasons;

  /// Non-fatal notes (audio node present, identity stages, ...).
  final List<String> warnings;

  /// Colour/filter stages in graph order (identity stages kept, with
  /// all enable flags off, so stage indices match node order).
  final List<GpuColourStage> stages;

  /// Normalized crop rect of the source frame (full frame if none).
  final double cropLeft;
  final double cropTop;
  final double cropWidth;
  final double cropHeight;

  /// Cropped frame width/height ratio, for fit-to-canvas geometry.
  final double frameAspect;

  /// Transform scale relative to fit-to-canvas (1 without transform).
  final double scale;

  /// Clockwise rotation in degrees (0 without transform).
  final double rotationDegrees;

  /// Clip opacity over the background (1 without transform).
  final double opacity;

  /// Layer offset as fractions of canvas width/height (N4b motion
  /// position keyframes resolved at the preview time; 0 centred).
  final double offsetX;
  final double offsetY;

  /// Canvas flips, applied in frame space before crop sampling
  /// (export: crop -> flip -> rotate; preview inverse-maps).
  final bool flipHorizontal;
  final bool flipVertical;

  /// Canvas frame border (drawn over the composited picture, the
  /// same drawbox export applies last).
  final double frameWidthFraction;
  final CanvasFrameStyle frameStyle;
  final List<double> frameRgb;

  /// Canvas background as [r, g, b] in 0..1. Alpha is dropped, as
  /// the export compiler's `color` source drops it.
  final List<double> backgroundRgb;

  final int sourceWidth;
  final int sourceHeight;

  /// Base-clip mask / chroma key carried by the shader (see
  /// [ShaderPreviewEffects]); null = none.
  final colour.Mask? mask;
  final colour.ChromaKey? chromaKey;

  /// Per-clip `gblur` sigma in source pixels (BlurNode), 0 = none.
  final double blurSigma;

  /// Range-effect `gblur` sigma in export-canvas pixels, 0 = none.
  final double rangeBlurSigma;

  /// Signed grade vignette angle in radians (negative =
  /// backward/lighten), 0 = none. Shader-carried grades only;
  /// full-grade CPU preview applies vignette inside the grade.
  final double vignetteAngle;

  /// Grade unsharp luma amount (`sharpness / 50`), 0 = none.
  final double sharpnessAmount;

  /// Export canvas size the range sigma is expressed against.
  final int canvasWidth;
  final int canvasHeight;

  bool get supported => unsupportedReasons.isEmpty;

  /// True when the only reasons the GPU shader cannot honour this
  /// graph are advanced colour-grade parts the CPU reference
  /// applies in full (N4a), so the CPU still-frame preview is a
  /// faithful route instead of the unsupported panel.
  final bool cpuCanHonour;

  /// Stages applied to the clip before compositing.
  int get preStageCount =>
      stages.where((stage) => stage.beforeTransform).length;

  /// Displayed clip size in pixels for a [targetWidth]x[targetHeight]
  /// canvas: fit-to-canvas (preserving [frameAspect]) times [scale],
  /// the same geometry the export compiler's scale+overlay produces.
  ({double width, double height}) displaySize(
    double targetWidth,
    double targetHeight,
  ) {
    final fitWidth = math.min(targetWidth, targetHeight * frameAspect);
    final width = fitWidth * scale;
    return (width: width, height: width / frameAspect);
  }

  /// Flat uniform floats in shader declaration order, ready for
  /// `FragmentShader.setFloat` indices 0..N-1. The sampler is set
  /// separately (`setImageSampler(0, image)`).
  ///
  /// Layout: uSize(2) uTextureSize(2) uBackground(4) uCrop(4)
  /// uGeometry(4) uControl(4) uOffset(2) uFrame(4), 8 stages
  /// x (A:4 + B:4), then uSpatial(4) uMaskA(4) uMaskB(4)
  /// uMaskC(4) uChromaA(4) uChromaB(4) = 114 floats.
  /// uControl.w packs flip code (1=h, 2=v, 3=both) + frame
  /// style index x4. uSpatial = (combined blur sigma in texture
  /// pixels, unsharp amount, signed vignette angle, unsharp
  /// sigma in texture pixels).
  List<double> uniformFloatsForSize({
    required double targetWidth,
    required double targetHeight,
    required double textureWidth,
    required double textureHeight,
  }) {
    if (targetWidth <= 0 || targetHeight <= 0) {
      throw ArgumentError(
        'target size must be positive, got ${targetWidth}x$targetHeight',
      );
    }
    if (textureWidth <= 0 || textureHeight <= 0) {
      throw ArgumentError(
        'texture size must be positive, got ${textureWidth}x$textureHeight',
      );
    }
    final display = displaySize(targetWidth, targetHeight);
    final radians = rotationDegrees * math.pi / 180.0;
    final floats = <double>[
      targetWidth,
      targetHeight,
      textureWidth,
      textureHeight,
      backgroundRgb[0],
      backgroundRgb[1],
      backgroundRgb[2],
      1.0,
      cropLeft,
      cropTop,
      cropWidth,
      cropHeight,
      display.width,
      display.height,
      math.cos(radians),
      math.sin(radians),
      opacity,
      preStageCount.toDouble(),
      stages.length.toDouble(),
      (flipHorizontal ? 1.0 : 0.0) +
          (flipVertical ? 2.0 : 0.0) +
          frameStyle.index * 4.0,
      offsetX,
      offsetY,
      frameRgb[0],
      frameRgb[1],
      frameRgb[2],
      frameStyle == CanvasFrameStyle.none ? 0.0 : frameWidthFraction,
    ];
    for (var i = 0; i < maxGpuColourStages; i++) {
      if (i < stages.length) {
        final stage = stages[i];
        final params = stage.params;
        floats.addAll([
          params.brightness,
          params.contrast,
          params.saturation,
          params.hueDegrees * math.pi / 180.0,
          params.hueSaturation,
          stage.lumaEnabled ? 1.0 : 0.0,
          stage.chromaEnabled ? 1.0 : 0.0,
          stage.hueEnabled ? 1.0 : 0.0,
        ]);
      } else {
        // Disabled identity stage: enable flags all off.
        floats.addAll([0.0, 1.0, 1.0, 0.0, 1.0, 0.0, 0.0, 0.0]);
      }
    }
    // Spatial uniforms, converted into texture pixels: per-clip
    // blur sigma is in source pixels, range blur sigma in
    // export-canvas pixels; combined in quadrature (two
    // Gaussians compose that way). Unsharp sigma is 1 source
    // pixel (export unsharp 5x5 kernel, fitted).
    final blurTexPx = blurSigma * textureWidth / sourceWidth;
    final rangeTexPx =
        canvasWidth > 0 ? rangeBlurSigma * textureWidth / canvasWidth : 0.0;
    final combinedBlur = math.sqrt(
      blurTexPx * blurTexPx + rangeTexPx * rangeTexPx,
    );
    floats.addAll([
      combinedBlur,
      sharpnessAmount,
      vignetteAngle,
      textureWidth / sourceWidth,
    ]);
    // Mask uniforms (see maskAlpha in the shader).
    final mask = this.mask;
    if (mask == null) {
      floats.addAll(List<double>.filled(12, 0));
    } else {
      final (type, angleDeg, centreX, centreY, p1, p2, corner) = switch (mask) {
        colour.LinearMask() => (
            1.0,
            mask.angleDegrees,
            0.5,
            0.5,
            mask.position,
            0.0,
            0.0,
          ),
        colour.CircleMask() => (
            2.0,
            mask.rotationDegrees,
            mask.centreX,
            mask.centreY,
            mask.radiusX,
            mask.radiusY,
            0.0,
          ),
        colour.RectMask() => (
            3.0,
            mask.rotationDegrees,
            mask.centreX,
            mask.centreY,
            mask.width,
            mask.height,
            mask.cornerRadius,
          ),
        // Custom polygon / brush cutout: no fixed-uniform shader
        // form; type 0 (no mask) here and buildGpuPreviewProgram
        // marks the graph unsupported so preview routes to the
        // labelled FFmpeg graph still (identical geq alpha).
        colour.PolygonMask() || colour.BrushMask() => (
            0.0,
            0.0,
            0.5,
            0.5,
            0.0,
            0.0,
            0.0,
          ),
      };
      floats.addAll([
        type,
        mask.feather,
        mask.invert ? 1.0 : 0.0,
        angleDeg * math.pi / 180.0,
        centreX,
        centreY,
        p1,
        p2,
        corner,
        0.0,
        0.0,
        0.0,
      ]);
    }
    // Chroma uniforms (see chromaAlpha in the shader).
    final chroma = chromaKey;
    if (chroma == null) {
      floats.addAll(List<double>.filled(8, 0));
    } else {
      floats.addAll([
        chroma.keyColor.r / 255.0,
        chroma.keyColor.g / 255.0,
        chroma.keyColor.b / 255.0,
        chroma.similarity,
        chroma.blend,
        1.0,
        0.0,
        0.0,
      ]);
    }
    return floats;
  }
}

/// Total float uniforms the shader declares (see layout above).
const int gpuUniformFloatCount = 26 + maxGpuColourStages * 8 + 24;

/// Resolves [graph] for GPU preview.
///
/// Throws [RenderValidationException] for an invalid graph (same as
/// export compilation — preview never silently fixes a bad graph).
/// A valid graph the shader cannot honour returns a program with
/// [GpuPreviewProgram.unsupportedReasons] instead of throwing, so the
/// UI can route to the fallback with the reasons on screen.
GpuPreviewProgram buildGpuPreviewProgram(
  RenderGraph graph, {
  /// Clip-local timeline seconds the motion keyframes resolve at
  /// (the playhead). Export compiles the whole animation; preview
  /// shows the identical tracks evaluated at this instant.
  double timeSeconds = 0,

  /// Base-clip mask/chroma + active range effect (see
  /// [ShaderPreviewEffects]).
  ShaderPreviewEffects effects = const ShaderPreviewEffects(),
}) {
  final report = requireValid(graph);
  final unsupported = <String>[];
  final warnings = <String>[
    for (final warning in report.warnings) warning.toString(),
  ];

  final transformIndex = graph.nodes.indexWhere(
    (node) => node is TransformNode || node is MotionTransformNode,
  );
  // Canvas depth: crop/flip/quarter+fine rotation/zoom/pan and a
  // colour background map onto the shader geometry exactly; blur /
  // image backgrounds and canvas+transform combinations do not
  // (the app routes those to an FFmpeg graph still — same graph,
  // labelled — never the raw clip).
  final canvas = graph.canvas;
  final needsCanvasStage = !canvas.transformIsIdentity ||
      canvas.backgroundKind != CanvasBackgroundKind.colour;
  if (canvas.backgroundKind != CanvasBackgroundKind.colour) {
    unsupported.add(
      'canvas ${canvas.backgroundKind.name} background is not '
      'drawn by the GPU shader; the FFmpeg graph still preview '
      'renders the identical graph instead',
    );
  }
  if (needsCanvasStage && transformIndex >= 0) {
    unsupported.add(
      'canvas transform combined with a transform/motion node is '
      'not reproduced by the GPU sampling model; the FFmpeg graph '
      'still preview renders the identical graph instead',
    );
  }

  var gradeUnsupported = false;
  var grainPresent = false;
  var blurSigma = 0.0;
  var vignetteAngle = 0.0;
  var sharpnessAmount = 0.0;
  final stages = <GpuColourStage>[];
  CropNode? crop;
  TransformNode? transform;
  MotionTransformNode? motionTransform;

  for (var i = 0; i < graph.nodes.length; i++) {
    final node = graph.nodes[i];
    switch (node) {
      case CropNode():
        crop = node;
        if (transformIndex >= 0 && i > transformIndex) {
          unsupported.add(
            'crop node after transform (nodes[$i]): export crops the '
            'composited canvas, which the GPU sampling model does not '
            'reproduce; move crop before transform or use the '
            'FFmpeg proxy preview',
          );
        }
      case TransformNode():
        transform = node;
      case MotionTransformNode():
        motionTransform = node;
      case ColourEqNode():
        stages.add(
          GpuColourStage(
            nodeIndex: i,
            nodeType: node.type,
            params: node.params,
            beforeTransform:
                !needsCanvasStage && (transformIndex < 0 || i < transformIndex),
          ),
        );
      case FilterPresetNode():
        stages.add(
          GpuColourStage(
            nodeIndex: i,
            nodeType: node.type,
            params: node.resolvedParams,
            beforeTransform:
                !needsCanvasStage && (transformIndex < 0 || i < transformIndex),
          ),
        );
      case ColourGradeNode():
        final adj = node.adjustment;
        // Vignette + sharpness are shader-carried spatial
        // uniforms; grain is temporal noise the shader cannot
        // reproduce; everything else advanced goes to the CPU
        // full-grade reference.
        final otherAdvanced = adj.exposure != 0 ||
            adj.highlights != 0 ||
            adj.shadows != 0 ||
            adj.temperature != 0 ||
            adj.tint != 0 ||
            adj.fade != 0 ||
            !node.hsl.isIdentity ||
            !node.curves.isIdentity ||
            !node.wheels.isIdentity ||
            node.hasLut;
        final shaderCarried =
            !otherAdvanced && adj.grain == 0 && node.hasAdvanced;
        stages.add(
          GpuColourStage(
            nodeIndex: i,
            nodeType: node.type,
            params: node.basicParams,
            beforeTransform:
                !needsCanvasStage && (transformIndex < 0 || i < transformIndex),
            grade: node,
            gradeShaderCarried: shaderCarried,
          ),
        );
        if (adj.grain != 0) {
          grainPresent = true;
          unsupported.add(
            'colour grade grain (nodes[$i]) is temporal FFmpeg '
            'noise (alls=${(adj.grain * 0.6).round()}:allf=t+u); '
            'a still shader/CPU pattern cannot match its pattern '
            'within tolerance, so the FFmpeg graph still renders '
            'the identical export graph instead',
          );
        }
        if (otherAdvanced) {
          gradeUnsupported = true;
          unsupported.add(
            'colour grade (nodes[$i]) has advanced parts '
            '(exposure/highlights/shadows/temperature/tint/fade/'
            'HSL/curves/wheels/LUT) the fixed GPU shader cannot carry; '
            'it previews brightness/contrast/saturation only, so '
            'the CPU reference applies the full grade to the '
            'still frame instead',
          );
        }
        if (shaderCarried) {
          // Multiple carried grades accumulate approximately
          // (angles/amounts add); export applies them in order.
          vignetteAngle +=
              adj.vignette.sign * adj.vignette.abs() / 100 * math.pi / 2;
          sharpnessAmount += adj.sharpness / 50;
        }
      case BlurNode():
        if (node.sigma > 0) {
          // Shader Gaussian taps (see gaussianStaged); multiple
          // blur nodes compose in quadrature. Blur after a
          // transform blurs the clip only in preview, while
          // export blurs the composited canvas — approximation
          // stated, not hidden.
          if (blurSigma > 0) {
            warnings.add(
              'multiple blur nodes combined in quadrature for '
              'shader preview (export applies them in order)',
            );
          }
          blurSigma = math.sqrt(
            blurSigma * blurSigma + node.sigma * node.sigma,
          );
          if (transformIndex >= 0 && i > transformIndex) {
            warnings.add(
              'blur node after transform (nodes[$i]): shader '
              'preview blurs the clip, export blurs the '
              'composited canvas including background',
            );
          }
        }
      case EffectKeyframesNode():
        if (!node.isIdentity) {
          unsupported.add(
            'animated effect parameters (nodes[$i]: blur/denoise/'
            'grade/effect-opacity keyframes) cannot be reproduced '
            'by the fixed GPU shader; the FFmpeg graph still '
            'renders the identical export fragment instead',
          );
        }
      case DenoiseNode():
        if (node.strength > 0) {
          unsupported.add(
            'denoise node (nodes[$i], nlmeans s=${node.strength}) '
            'cannot be reproduced by the shader within tolerance; '
            'the FFmpeg graph still renders the identical export '
            'graph instead',
          );
        }
      case TextOverlayNode():
        unsupported.add(
          'text overlay (nodes[$i]) is not drawn by the GPU shader; '
          'text shaping/rasterization is the S9 text engine. Use the '
          'FFmpeg proxy preview for graphs with text',
        );
      case AudioNode():
        warnings.add(
          'audio node (nodes[$i]) does not affect the preview '
          'picture; preview audio is not proven by this path',
        );
    }
  }

  // Range-effect preset: a post-transform colour stage, like
  // the export timeline-enabled filter over the whole frame
  // (overlay/text layers above the base are not range-effected
  // in preview; export effects them too — labelled in docs/UI).
  if (effects.rangePreset != null) {
    stages.add(
      GpuColourStage(
        nodeIndex: -1,
        nodeType: 'rangePreset',
        params: effects.rangePreset!.params,
        beforeTransform: false,
      ),
    );
  }
  // Adjustment layers: post-transform grade stages in track
  // order, after the range preset (the adjustment track sits
  // above the effects track in the usual layout; export applies
  // strict track order — labelled approximation when a user
  // stacks them the other way). The fixed shader cannot carry a
  // full grade, so these route to the CPU reference like an
  // advanced clip grade; grain and a second, different LUT
  // cannot be honoured there and route to the FFmpeg graph
  // still, which compiles the identical split/blend fragment.
  if (effects.adjustmentUnreadable) {
    unsupported.add(
      'adjustment layer data is unreadable; export refuses it '
      'and preview cannot show the ungraded frame as the result',
    );
  }
  final baseGradeLutPaths = <String>{
    for (final stage in stages)
      if (stage.grade != null && stage.grade!.hasLut) stage.grade!.lutPath!,
  };
  final adjustmentLutPaths = <String>{
    for (final layer in effects.adjustmentLayers)
      if (layer.grade.hasLut) layer.grade.lutPath!,
  };
  final lutConflict = adjustmentLutPaths.length > 1 ||
      (adjustmentLutPaths.isNotEmpty &&
          baseGradeLutPaths.isNotEmpty &&
          !baseGradeLutPaths.containsAll(adjustmentLutPaths));
  for (var i = 0; i < effects.adjustmentLayers.length; i++) {
    final layer = effects.adjustmentLayers[i];
    stages.add(
      GpuColourStage(
        nodeIndex: -2 - i,
        nodeType: 'adjustmentLayer',
        params: layer.grade.basicParams,
        beforeTransform: false,
        grade: layer.grade,
        gradeOpacity: layer.opacity.clamp(0.0, 1.0).toDouble(),
      ),
    );
    if (layer.grade.adjustment.grain != 0) {
      grainPresent = true;
      unsupported.add(
        'adjustment layer grain is temporal FFmpeg noise; the '
        'FFmpeg graph still renders the identical export '
        'fragment instead',
      );
    }
  }
  if (effects.adjustmentLayers.isNotEmpty) {
    gradeUnsupported = true;
    unsupported.add(
      'colour grade (adjustment layer) applies over the tracks '
      'below it; the fixed GPU shader cannot carry a full '
      'grade, so the CPU reference applies it to the still '
      'frame instead',
    );
    if (lutConflict) {
      unsupported.add(
        'adjustment layer LUT differs from the clip grade LUT; '
        'the CPU still carries one parsed LUT, so the FFmpeg '
        'graph still renders the identical export fragment '
        'instead',
      );
    }
  }
  if (effects.rangeDenoise) {
    unsupported.add(
      'range-effect denoise (nlmeans) cannot be reproduced by '
      'the shader within tolerance; the FFmpeg graph still '
      'renders the identical export graph instead',
    );
  }
  final mask = effects.mask;
  if (mask is colour.PolygonMask || mask is colour.BrushMask) {
    unsupported.add(
      '${mask is colour.PolygonMask ? 'custom-shape (polygon)' : 'brush cutout'} '
      'mask cannot be carried by the fixed GPU shader uniforms; '
      'the FFmpeg graph still renders the identical geq mask '
      'alpha instead',
    );
  }
  final chroma = effects.chromaKey;
  if (chroma != null && chroma.spill > 0) {
    unsupported.add(
      chroma.resolvedSpillType == null
          ? 'chroma key despill requested but no spill type '
              'resolves for the key colour; export refuses this '
              'graph, preview cannot show it as applied'
          : 'chroma key despill (${chroma.resolvedSpillType!.name}, '
              'mix=${chroma.spill}) cannot be matched by the '
              'shader within tolerance; the FFmpeg graph still '
              'renders chromakey+despill exactly instead',
    );
  }

  if (stages.length > maxGpuColourStages) {
    unsupported.add(
      '${stages.length} colour/filter stages exceed the shader '
      'capacity of $maxGpuColourStages; use the FFmpeg proxy preview',
    );
  }

  // Combined crop rect: canvas crop first, CropNode fractions of
  // the canvas-cropped frame (compiler order).
  final canvasCropW = 1 - canvas.cropLeft - canvas.cropRight;
  final canvasCropH = 1 - canvas.cropTop - canvas.cropBottom;
  final cropLeft = canvas.cropLeft + (crop?.left ?? 0) * canvasCropW;
  final cropTop = canvas.cropTop + (crop?.top ?? 0) * canvasCropH;
  final cropWidth = (crop?.width ?? 1.0) * canvasCropW;
  final cropHeight = (crop?.height ?? 1.0) * canvasCropH;
  var frameWPx = cropWidth * graph.source.width;
  var frameHPx = cropHeight * graph.source.height;
  if (canvas.rotationQuarterTurns.isOdd) {
    final tmp = frameWPx;
    frameWPx = frameHPx;
    frameHPx = tmp;
  }
  // Export fits the fine-rotated bounding box, then zooms; the
  // shader fits the unrotated rect. Fold the ratio into scale so
  // both display the identical size (aspect-only, target-free).
  var canvasScale = canvas.zoom;
  if (canvas.rotationDegrees != 0) {
    final radians = canvas.rotationDegrees * math.pi / 180.0;
    final bboxW =
        frameWPx * math.cos(radians).abs() + frameHPx * math.sin(radians).abs();
    final bboxH =
        frameWPx * math.sin(radians).abs() + frameHPx * math.cos(radians).abs();
    final exportFit = math.min(canvas.width / bboxW, canvas.height / bboxH);
    final shaderFit = math.min(
      canvas.width / frameWPx,
      canvas.height / frameHPx,
    );
    canvasScale *= exportFit / shaderFit;
  }
  final argb = graph.canvas.backgroundColorArgb;
  final frameArgb = canvas.frameColorArgb;

  return GpuPreviewProgram(
    graphHash: graph.graphHash,
    unsupportedReasons: List.unmodifiable(unsupported),
    warnings: List.unmodifiable(warnings),
    stages: List.unmodifiable(stages),
    cropLeft: cropLeft,
    cropTop: cropTop,
    cropWidth: cropWidth,
    cropHeight: cropHeight,
    frameAspect: frameWPx / frameHPx,
    scale: (motionTransform?.evaluateAt(timeSeconds).scale ??
            transform?.scale ??
            1.0) *
        canvasScale,
    rotationDegrees:
        (motionTransform?.evaluateAt(timeSeconds).rotationDegrees ??
                transform?.rotationDegrees ??
                0.0) +
            canvas.rotationQuarterTurns * 90 +
            canvas.rotationDegrees,
    opacity: motionTransform?.evaluateAt(timeSeconds).opacity ??
        transform?.opacity ??
        1.0,
    offsetX:
        (motionTransform?.evaluateAt(timeSeconds).offsetX ?? 0) + canvas.panX,
    offsetY:
        (motionTransform?.evaluateAt(timeSeconds).offsetY ?? 0) + canvas.panY,
    flipHorizontal: canvas.flipHorizontal,
    flipVertical: canvas.flipVertical,
    frameWidthFraction: canvas.frameWidthFraction,
    frameStyle: canvas.frameStyle,
    frameRgb: [
      ((frameArgb >> 16) & 0xFF) / 255.0,
      ((frameArgb >> 8) & 0xFF) / 255.0,
      (frameArgb & 0xFF) / 255.0,
    ],
    backgroundRgb: [
      ((argb >> 16) & 0xFF) / 255.0,
      ((argb >> 8) & 0xFF) / 255.0,
      (argb & 0xFF) / 255.0,
    ],
    sourceWidth: graph.source.width,
    sourceHeight: graph.source.height,
    mask: effects.mask,
    chromaKey: effects.chromaKey,
    blurSigma: blurSigma,
    rangeBlurSigma: effects.rangeBlurSigma,
    vignetteAngle: vignetteAngle,
    sharpnessAmount: sharpnessAmount,
    canvasWidth: graph.canvas.width,
    canvasHeight: graph.canvas.height,
    // CPU can honour the graph when every unsupported reason is the
    // advanced-grade one (grain/denoise/despill/text/crop-order/
    // capacity reasons route to the FFmpeg graph still instead;
    // mask/chroma/blur/range are implemented in the CPU reference
    // with the identical math, so they do not block it).
    cpuCanHonour: gradeUnsupported &&
        !grainPresent &&
        !effects.adjustmentUnreadable &&
        unsupported.every((r) => r.startsWith('colour grade (')),
  );
}

/// Which preview path to use, decided honestly from what is actually
/// available. There is deliberately no "show raw clip" outcome.
enum GpuPreviewPath {
  /// Fragment shader over the source frame texture.
  gpuShader,

  /// Same graph rendered by [renderCpuReference] (still preview =
  /// export graph, just slower / lower resolution).
  cpuReference,

  /// Nothing can honour the graph right now; show the reasons.
  unsupported,
}

/// The fallback decision plus the reason to surface in the UI/logs.
class GpuFallbackDecision {
  const GpuFallbackDecision(this.path, this.reason);

  final GpuPreviewPath path;
  final String reason;
}

/// Decides the preview path.
///
/// [shaderLoaded] is whether the platform actually compiled/loaded
/// the fragment program; [hasSourceFrame] whether a decoded source
/// frame (platform texture frame) exists to sample. A graph the
/// shader cannot honour can still use the CPU reference only when
/// [cpuCanHonour] is true — the CPU reference implements the same
/// stage model, so text/crop-after-transform graphs are unsupported
/// there too and must go to the FFmpeg proxy preview instead.
GpuFallbackDecision decideGpuFallback({
  required GpuPreviewProgram program,
  required bool shaderLoaded,
  required bool hasSourceFrame,
  bool cpuFallbackAvailable = true,
}) {
  if (!hasSourceFrame) {
    return const GpuFallbackDecision(
      GpuPreviewPath.unsupported,
      'no decoded source frame yet; preview cannot show the clip '
      'until import/decode provides one',
    );
  }
  if (!program.supported) {
    if (program.cpuCanHonour && cpuFallbackAvailable) {
      return const GpuFallbackDecision(
        GpuPreviewPath.cpuReference,
        'advanced colour grade: CPU preview applies the full grade '
        '(adjustment/HSL/curves/wheels/LUT, adjustment layers) '
        'to the still frame; export '
        'applies the same grade via FFmpeg filters (close, not '
        'pixel-identical; device GPU parity NOT RUN)',
      );
    }
    return GpuFallbackDecision(
      GpuPreviewPath.unsupported,
      'GPU shader cannot honour this graph: '
      '${program.unsupportedReasons.join('; ')}. '
      'The FFmpeg graph still renders the identical export graph '
      'for this graph; the unfiltered clip is never shown as '
      'preview',
    );
  }
  if (shaderLoaded) {
    return const GpuFallbackDecision(
      GpuPreviewPath.gpuShader,
      'fragment shader loaded; rendering the export graph on GPU',
    );
  }
  if (cpuFallbackAvailable) {
    return const GpuFallbackDecision(
      GpuPreviewPath.cpuReference,
      'fragment shader unavailable on this platform/session; '
      'rendering the same graph with the CPU reference',
    );
  }
  return const GpuFallbackDecision(
    GpuPreviewPath.unsupported,
    'fragment shader unavailable and CPU fallback disabled; '
    'preview is unavailable rather than unfiltered',
  );
}

/// Applies one colour stage to an RGB triple (0..1), with the exact
/// formulas the shader uses. Public so tests and the parity tool can
/// pin the math without rendering a frame.
List<double> applyColourStageRgb(
  double r,
  double g,
  double b,
  ColourParams params,
) {
  if (params.isIdentity) return [r, g, b];
  double clamp01(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);
  var rgb = [r, g, b];
  // colorbalance brightness (additive, saturates at |b| = 0.7 in
  // export; preview clamps the same way) then curves contrast.
  if (params.brightness != 0 || params.contrast != 1.0) {
    final shift = params.brightness.clamp(-0.7, 0.7);
    rgb = [
      for (final v in rgb)
        clamp01(0.5 + (clamp01(v + shift) - 0.5) * params.contrast),
    ];
  }
  // hue saturation + rotation on the BT.601 chroma vector.
  final chromaScale = params.saturation * params.hueSaturation;
  if (params.hueDegrees != 0 || chromaScale != 1.0) {
    final y = 16.0 / 255.0 +
        (219.0 / 255.0) * (0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2]);
    var cb = 128.0 / 255.0 +
        (224.0 / 255.0) *
            (-0.168736 * rgb[0] - 0.331264 * rgb[1] + 0.5 * rgb[2]);
    var cr = 128.0 / 255.0 +
        (224.0 / 255.0) *
            (0.5 * rgb[0] - 0.418688 * rgb[1] - 0.081312 * rgb[2]);
    final radians = params.hueDegrees * math.pi / 180.0;
    final c = math.cos(radians);
    final sn = math.sin(radians);
    final u = cb - 128.0 / 255.0;
    final v = cr - 128.0 / 255.0;
    cb = 128.0 / 255.0 + chromaScale * (c * u - sn * v);
    cr = 128.0 / 255.0 + chromaScale * (sn * u + c * v);
    final yy = (y - 16.0 / 255.0) * (255.0 / 219.0);
    final uu = (cb - 128.0 / 255.0) * (255.0 / 224.0);
    final vv = (cr - 128.0 / 255.0) * (255.0 / 224.0);
    rgb = [
      clamp01(yy + 1.402 * vv),
      clamp01(yy - 0.344136 * uu - 0.714136 * vv),
      clamp01(yy + 1.772 * uu),
    ];
  }
  return rgb;
}

/// Chroma-key alpha for an RGB triple (0..1): identical math to
/// the shader `chromaAlpha` (RGB distance x 0.45 fitted to
/// FFmpeg `chromakey`; despill is not modelled here — despill
/// graphs take the FFmpeg graph-still fallback).
double chromaKeyAlpha(double r, double g, double b, colour.ChromaKey key) {
  final dr = r - key.keyColor.r / 255.0;
  final dg = g - key.keyColor.g / 255.0;
  final db = b - key.keyColor.b / 255.0;
  final d = math.sqrt(dr * dr + dg * dg + db * db) * 0.45;
  if (key.blend <= 0) return d < key.similarity ? 0 : 1;
  return ((d - key.similarity) / key.blend).clamp(0.0, 1.0);
}

/// Grade vignette factor at normalised frame point ([u], [v]) for
/// a frame of [frameWidth]x[frameHeight] pixels and signed
/// [angleRadians]: `cos^4(angle * d/corner)`, identical to the
/// shader and fitted to FFmpeg `vignette` (negative angle =
/// backward/lighten, reciprocal capped).
double vignetteFactorAt(
  double u,
  double v,
  double frameWidth,
  double frameHeight,
  double angleRadians,
) {
  if (angleRadians == 0) return 1;
  final dx = (u - 0.5) * frameWidth;
  final dy = (v - 0.5) * frameHeight;
  final corner = math.sqrt(
    frameWidth * frameWidth / 4 + frameHeight * frameHeight / 4,
  );
  final t = corner > 0 ? math.sqrt(dx * dx + dy * dy) / corner : 0.0;
  final c = math.cos(angleRadians.abs() * t);
  final f = c * c * c * c;
  return angleRadians > 0 ? f : 1.0 / math.max(f, 0.05);
}

/// Applies a vignette [factor] to an RGB triple in limited-range
/// YUV (luma toward 0, chroma toward 128), identical to the
/// shader and to FFmpeg `vignette` on yuv420p export frames.
List<double> applyVignetteRgb(double r, double g, double b, double factor) {
  if (factor == 1) return [r, g, b];
  double clamp01(double x) => x.clamp(0.0, 1.0);
  var y = 16.0 / 255.0 + (219.0 / 255.0) * (0.299 * r + 0.587 * g + 0.114 * b);
  var u = 128.0 / 255.0 +
      (224.0 / 255.0) * (-0.168736 * r - 0.331264 * g + 0.5 * b);
  var v =
      128.0 / 255.0 + (224.0 / 255.0) * (0.5 * r - 0.418688 * g - 0.081312 * b);
  y *= factor;
  u = 128.0 / 255.0 + (u - 128.0 / 255.0) * factor;
  v = 128.0 / 255.0 + (v - 128.0 / 255.0) * factor;
  final yy = (y - 16.0 / 255.0) * (255.0 / 219.0);
  final uu = (u - 128.0 / 255.0) * (255.0 / 224.0);
  final vv = (v - 128.0 / 255.0) * (255.0 / 224.0);
  return [
    clamp01(yy + 1.402 * vv),
    clamp01(yy - 0.344136 * uu - 0.714136 * vv),
    clamp01(yy + 1.772 * uu),
  ];
}

/// CPU model of FFmpeg `colorbalance` for the lift/gamma/gain
/// wheels: each band's per-channel offsets (the package's
/// [colour.ColourWheel.rgbOffsets]) weighted by how much the
/// pixel's lightness belongs to that band — shadows fade out by
/// mid-grey, highlights fade in from mid-grey, midtones peak at
/// mid-grey — scaled like the filter's additive shift. With
/// preserve-lightness the mean shift is removed so the wheel
/// recolours without brightening. Documented approximation of
/// the filter's internal weighting, not pixel-identical; the
/// direction and band selectivity match (measured in tests
/// against real FFmpeg pixels, device parity NOT RUN).
List<double> applyColourWheelsRgb(
  double r,
  double g,
  double b,
  colour.ColourWheels wheels,
) {
  if (wheels.isIdentity) return [r, g, b];
  double clamp01(double x) => x < 0 ? 0 : (x > 1 ? 1 : x);
  final lightness =
      (math.max(r, math.max(g, b)) + math.min(r, math.min(g, b))) / 2;
  // Band weights measured against real FFmpeg `colorbalance`
  // on a grey ramp: shadows act below lightness ~0.25, midtones
  // peak near 0.25 and fade by ~0.44, highlights rise from
  // ~0.25 to a plateau by ~0.44. (The filter's exact internal
  // weighting differs in detail; direction/selectivity match.)
  double clamp01w(double x) => x < 0 ? 0 : (x > 1 ? 1 : x);
  final shadowWeight = clamp01w(1 - lightness / 0.25);
  final midWeight = clamp01w(1 - (lightness - 0.25).abs() / 0.25);
  final highlightWeight = clamp01w((lightness - 0.25) / 0.19);
  final lift = wheels.lift.rgbOffsets;
  final gamma = wheels.gamma.rgbOffsets;
  final gain = wheels.gain.rgbOffsets;
  var shifts = [
    lift.r * shadowWeight + gamma.r * midWeight + gain.r * highlightWeight,
    lift.g * shadowWeight + gamma.g * midWeight + gain.g * highlightWeight,
    lift.b * shadowWeight + gamma.b * midWeight + gain.b * highlightWeight,
  ];
  if (wheels.preserveLightness) {
    final mean = (shifts[0] + shifts[1] + shifts[2]) / 3;
    shifts = [for (final shift in shifts) shift - mean];
  }
  // colorbalance offsets are additive in 0..1; measured throw
  // is ~0.7x the offset at full band weight.
  return [
    clamp01(r + shifts[0] * 0.7),
    clamp01(g + shifts[1] * 0.7),
    clamp01(b + shifts[2] * 0.7),
  ];
}

/// Applies a full colour grade to an RGB triple (0..1), in the same
/// order the export compiler emits the FFmpeg chain: adjustment,
/// HSL, curves, wheels, LUT. This is the CPU still-preview model for the
/// advanced grade parts the GPU shader cannot carry.
///
/// Honest approximations vs the FFmpeg filters (preview is close,
/// not pixel-identical; device parity NOT RUN): exposure is a
/// 2^(slider/50) gain, temperature/tint are linear white-balance
/// gains, highlights/shadows/fade reuse the package tone-curve
/// points, HSL uses the package triangular-falloff reference
/// (export `huesaturation` differs in detail), curves evaluate the
/// same PCHIP model, LUT samples trilinearly (export defaults to
/// tetrahedral) blended by intensity, vignette is the fitted
/// `cos^4` model (see [vignetteFactorAt]), grain is deterministic
/// hash noise (grain graphs route to the FFmpeg graph still in
/// the app; this path remains for direct callers), and sharpness
/// (spatial `unsharp`) is applied by the shader/CPU spatial
/// pipeline when it is the grade's only advanced part, not here.
List<double> applyColourGradeRgb(
  double r,
  double g,
  double b,
  ColourGradeNode grade, {
  colour.CubeLut? lut,
  double u = 0.5,
  double v = 0.5,
  int pixelX = 0,
  int pixelY = 0,
  double frameWidth = 16,
  double frameHeight = 9,
}) {
  double clamp01(double x) => x < 0 ? 0 : (x > 1 ? 1 : x);
  final adj = grade.adjustment;
  var rgb = [r, g, b];

  // Exposure first, matching the adjustment chain order.
  if (adj.exposure != 0) {
    final gain = math.pow(2, adj.exposure / 50).toDouble();
    rgb = [for (final c in rgb) clamp01(c * gain)];
  }
  // Brightness/contrast/saturation: identical stage math to the
  // shader and the colorbalance/curves/hue export chain.
  rgb = applyColourStageRgb(rgb[0], rgb[1], rgb[2], grade.basicParams);
  // Temperature (+ warmer: red up, blue down) and tint (+ magenta:
  // green down, red/blue up) as linear gains approximating
  // colortemperature / colorbalance midtones.
  if (adj.temperature != 0 || adj.tint != 0) {
    final t = adj.temperature / 100;
    final m = adj.tint / 100;
    rgb = [
      clamp01(rgb[0] * (1 + 0.18 * t) + 0.05 * m),
      clamp01(rgb[1] * (1 + 0.04 * t) - 0.08 * m),
      clamp01(rgb[2] * (1 - 0.18 * t) + 0.05 * m),
    ];
  }
  // Highlights/shadows/fade: same master tone-curve points the
  // package compiles to `curves`.
  if (adj.highlights != 0 || adj.shadows != 0 || adj.fade != 0) {
    final lift = adj.fade / 100 * 0.25;
    final rawY = <double>[
      lift,
      0.25 + adj.shadows * 0.0015,
      0.5,
      0.75 + adj.highlights * 0.0015,
      1 - lift,
    ];
    final xs = [0.0, 0.25, 0.5, 0.75, 1.0];
    var floor = 0.0;
    final points = <colour.CurvePoint>[];
    for (var i = 0; i < xs.length; i++) {
      final y = clamp01(math.max(rawY[i], floor));
      floor = y;
      points.add(colour.CurvePoint(xs[i], y));
    }
    final curve = colour.ToneCurve(points);
    rgb = [for (final c in rgb) curve.evaluate(c)];
  }
  // Vignette: fitted cos^4 model (see vignetteFactorAt).
  if (adj.vignette != 0) {
    final angle = adj.vignette.sign * adj.vignette.abs() / 100 * math.pi / 2;
    final factor = vignetteFactorAt(u, v, frameWidth, frameHeight, angle);
    rgb = applyVignetteRgb(rgb[0], rgb[1], rgb[2], factor);
  }
  // Grain: deterministic per-pixel hash noise (export noise is
  // temporal uniform; a still preview cannot match its pattern).
  if (adj.grain != 0) {
    var hash = (pixelX * 374761393 + pixelY * 668265263) & 0xFFFFFFFF;
    hash = ((hash ^ (hash >> 13)) * 1274126177) & 0xFFFFFFFF;
    final noise = (((hash ^ (hash >> 16)) & 0xFFFF) / 0xFFFF - 0.5) *
        (adj.grain / 100) *
        0.35;
    rgb = [for (final c in rgb) clamp01(c + noise)];
  }
  // HSL per-hue: package reference model.
  if (!grade.hsl.isIdentity) {
    final out = grade.hsl.applyToRgb(
      colour.RgbColor(
        (clamp01(rgb[0]) * 255).round(),
        (clamp01(rgb[1]) * 255).round(),
        (clamp01(rgb[2]) * 255).round(),
      ),
    );
    rgb = [out.r / 255, out.g / 255, out.b / 255];
  }
  // Tone curves: master, then per-channel (FFmpeg curves applies
  // master and channel curves in one filter; order here matches
  // the documented preview model).
  if (!grade.curves.isIdentity) {
    final master = grade.curves.master;
    if (master != null && !master.isIdentity) {
      rgb = [for (final c in rgb) master.evaluate(c)];
    }
    final channels = [grade.curves.red, grade.curves.green, grade.curves.blue];
    for (var i = 0; i < 3; i++) {
      final curve = channels[i];
      if (curve != null && !curve.isIdentity) {
        rgb[i] = curve.evaluate(rgb[i]);
      }
    }
  }
  // Colour wheels (export `colorbalance`) after curves.
  if (!grade.wheels.isIdentity) {
    rgb = applyColourWheelsRgb(rgb[0], rgb[1], rgb[2], grade.wheels);
  }
  // LUT last, blended by intensity (export split/blend).
  if (grade.hasLut) {
    if (lut == null) {
      throw StateError(
        'colour grade LUT "${grade.lutName ?? grade.lutPath}" needs '
        'its parsed .cube data for CPU preview; refusing to preview '
        'without it',
      );
    }
    final sampled = lut.sampleTrilinear(rgb[0], rgb[1], rgb[2]);
    final t = grade.lutIntensity;
    rgb = [
      clamp01(rgb[0] + (sampled.r - rgb[0]) * t),
      clamp01(rgb[1] + (sampled.g - rgb[1]) * t),
      clamp01(rgb[2] + (sampled.b - rgb[2]) * t),
    ];
  }
  return rgb;
}

/// An RGBA8888 frame (row-major, top-left origin).
class RgbaImage {
  RgbaImage(this.width, this.height, this.pixels) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('image size must be positive, got ${width}x$height');
    }
    if (pixels.length != width * height * 4) {
      throw ArgumentError(
        'pixels length ${pixels.length} != ${width}x$height RGBA '
        '(${width * height * 4})',
      );
    }
  }

  factory RgbaImage.solid(
    int width,
    int height,
    int r,
    int g,
    int b, [
    int a = 255,
  ]) {
    final pixels = Uint8List(width * height * 4);
    for (var i = 0; i < pixels.length; i += 4) {
      pixels[i] = r;
      pixels[i + 1] = g;
      pixels[i + 2] = b;
      pixels[i + 3] = a;
    }
    return RgbaImage(width, height, pixels);
  }

  final int width;
  final int height;
  final Uint8List pixels;

  /// [r, g, b, a] at (x, y), each 0..255.
  List<int> pixelAt(int x, int y) {
    final i = (y * width + x) * 4;
    return [pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]];
  }
}

/// Renders [program] over [source] at [targetWidth]x[targetHeight]
/// on CPU, with the identical math the shader runs (bilinear
/// sampling clamped inside the crop rect, same stage order, same
/// geometry). This is the headless golden-test reference and the
/// honest fallback path.
///
/// Throws [StateError] when the program is unsupported and not
/// [GpuPreviewProgram.cpuCanHonour] — the CPU reference does not
/// pretend to draw text either. Advanced colour grades are applied
/// in full here (see [applyColourGradeRgb]).
RgbaImage renderCpuReference(
  GpuPreviewProgram program,
  RgbaImage source, {
  required int targetWidth,
  required int targetHeight,

  /// Parsed `.cube` data when the graph's grade carries a LUT
  /// (the caller reads the file; this package stays pure). A grade
  /// LUT without it throws instead of previewing ungraded.
  colour.CubeLut? lut,
}) {
  if (!program.supported && !program.cpuCanHonour) {
    throw StateError(
      'CPU reference cannot honour this graph: '
      '${program.unsupportedReasons.join('; ')}',
    );
  }
  if (targetWidth <= 0 || targetHeight <= 0) {
    throw ArgumentError(
      'target size must be positive, got ${targetWidth}x$targetHeight',
    );
  }
  final display = program.displaySize(
    targetWidth.toDouble(),
    targetHeight.toDouble(),
  );
  final radians = program.rotationDegrees * math.pi / 180.0;
  final cosR = math.cos(radians);
  final sinR = math.sin(radians);
  final out = Uint8List(targetWidth * targetHeight * 4);

  List<double> sampleBilinear(double u, double v) {
    // Clamp inside the crop rect, half-texel inset, as in the shader.
    final insetU = 0.5 / source.width;
    final insetV = 0.5 / source.height;
    final cu = u.clamp(
      program.cropLeft + insetU,
      program.cropLeft + program.cropWidth - insetU,
    );
    final cv = v.clamp(
      program.cropTop + insetV,
      program.cropTop + program.cropHeight - insetV,
    );
    final x = cu * source.width - 0.5;
    final y = cv * source.height - 0.5;
    final x0 = x.floor().clamp(0, source.width - 1);
    final y0 = y.floor().clamp(0, source.height - 1);
    final x1 = math.min(x0 + 1, source.width - 1);
    final y1 = math.min(y0 + 1, source.height - 1);
    final fx = (x - x0).clamp(0.0, 1.0);
    final fy = (y - y0).clamp(0.0, 1.0);
    List<double> texel(int px, int py) {
      final i = (py * source.width + px) * 4;
      return [
        source.pixels[i] / 255.0,
        source.pixels[i + 1] / 255.0,
        source.pixels[i + 2] / 255.0,
        source.pixels[i + 3] / 255.0,
      ];
    }

    final topLeft = texel(x0, y0);
    final topRight = texel(x1, y0);
    final bottomLeft = texel(x0, y1);
    final bottomRight = texel(x1, y1);
    return [
      for (var c = 0; c < 4; c++)
        (topLeft[c] * (1 - fx) + topRight[c] * fx) * (1 - fy) +
            (bottomLeft[c] * (1 - fx) + bottomRight[c] * fx) * fy,
    ];
  }

  // Spatial pipeline, identical math to the shader: staged
  // colour per tap, 13x13 Gaussian at step sigma/2, luma unsharp,
  // fitted vignette, mask/chroma alpha. Sigmas convert into
  // source-frame pixels (per-clip blur is in graph-source
  // pixels, range blur in export-canvas pixels).
  final blurSourcePx = program.blurSigma * source.width / program.sourceWidth;
  final rangeSourcePx = program.canvasWidth > 0
      ? program.rangeBlurSigma * source.width / program.canvasWidth
      : 0.0;
  final combinedBlurPx = math.sqrt(
    blurSourcePx * blurSourcePx + rangeSourcePx * rangeSourcePx,
  );
  final sharpenSigmaPx = source.width / program.sourceWidth;

  List<double> stagedAt(
    double sampleU,
    double sampleV,
    double frameU,
    double frameV,
    int px,
    int py,
  ) {
    final texel = sampleBilinear(sampleU, sampleV);
    var fg = [texel[0], texel[1], texel[2]];
    for (final stage in program.stages) {
      if (!stage.beforeTransform) break;
      fg = stage.grade != null && !stage.gradeShaderCarried
          ? applyColourGradeRgb(
              fg[0],
              fg[1],
              fg[2],
              stage.grade!,
              lut: lut,
              u: frameU,
              v: frameV,
              pixelX: px,
              pixelY: py,
              frameWidth: display.width,
              frameHeight: display.height,
            )
          : applyColourStageRgb(fg[0], fg[1], fg[2], stage.params);
    }
    return fg;
  }

  List<double> gaussianStaged(
    double sampleU,
    double sampleV,
    double sigmaPx,
    double frameU,
    double frameV,
    int px,
    int py,
  ) {
    if (sigmaPx <= 0.01) {
      return stagedAt(sampleU, sampleV, frameU, frameV, px, py);
    }
    final stepU = sigmaPx * 0.5 / source.width;
    final stepV = sigmaPx * 0.5 / source.height;
    final sum = [0.0, 0.0, 0.0];
    var weightSum = 0.0;
    for (var j = -6; j <= 6; j++) {
      for (var i = -6; i <= 6; i++) {
        final w = math.exp(-(i * i + j * j) / 8);
        final tap = stagedAt(
          sampleU + i * stepU,
          sampleV + j * stepV,
          frameU,
          frameV,
          px,
          py,
        );
        for (var c = 0; c < 3; c++) {
          sum[c] += w * tap[c];
        }
        weightSum += w;
      }
    }
    return [for (var c = 0; c < 3; c++) sum[c] / weightSum];
  }

  double lumaOf(List<double> rgb) =>
      0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2];

  for (var py = 0; py < targetHeight; py++) {
    for (var px = 0; px < targetWidth; px++) {
      // Pixel centres, matching FlutterFragCoord at pixel centres.
      final dx = px + 0.5 - targetWidth / 2 - program.offsetX * targetWidth;
      final dy = py + 0.5 - targetHeight / 2 - program.offsetY * targetHeight;
      final qx = dx * cosR + dy * sinR;
      final qy = -dx * sinR + dy * cosR;
      var frameU = qx / display.width + 0.5;
      var frameV = qy / display.height + 0.5;
      if (program.flipHorizontal) frameU = 1 - frameU;
      if (program.flipVertical) frameV = 1 - frameV;
      var colour = List<double>.of(program.backgroundRgb);
      if (frameU >= 0 && frameU <= 1 && frameV >= 0 && frameV <= 1) {
        final sampleU = program.cropLeft + frameU * program.cropWidth;
        final sampleV = program.cropTop + frameV * program.cropHeight;
        final texel = sampleBilinear(sampleU, sampleV);
        final centre = stagedAt(sampleU, sampleV, frameU, frameV, px, py);
        var fg = combinedBlurPx > 0.01
            ? gaussianStaged(
                sampleU,
                sampleV,
                combinedBlurPx,
                frameU,
                frameV,
                px,
                py,
              )
            : centre;
        if (program.sharpnessAmount != 0) {
          final blurred = gaussianStaged(
            sampleU,
            sampleV,
            math.max(sharpenSigmaPx, 0.01),
            frameU,
            frameV,
            px,
            py,
          );
          final delta =
              program.sharpnessAmount * (lumaOf(centre) - lumaOf(blurred));
          fg = [for (var c = 0; c < 3; c++) (fg[c] + delta).clamp(0.0, 1.0)];
        }
        if (program.vignetteAngle != 0) {
          final factor = vignetteFactorAt(
            frameU,
            frameV,
            display.width,
            display.height,
            program.vignetteAngle,
          );
          fg = applyVignetteRgb(fg[0], fg[1], fg[2], factor);
        }
        var alpha = texel[3] * program.opacity;
        if (program.mask != null) {
          alpha *= program.mask!.evaluateAlpha(
            (px + 0.5) / targetWidth,
            (py + 0.5) / targetHeight,
          );
        }
        if (program.chromaKey != null) {
          alpha *= chromaKeyAlpha(fg[0], fg[1], fg[2], program.chromaKey!);
        }
        alpha = alpha.clamp(0.0, 1.0);
        colour = [
          for (var c = 0; c < 3; c++) colour[c] * (1 - alpha) + fg[c] * alpha,
        ];
      }
      var seenPre = 0;
      for (final stage in program.stages) {
        if (stage.beforeTransform) {
          seenPre++;
          continue;
        }
        final graded = stage.grade != null && !stage.gradeShaderCarried
            ? applyColourGradeRgb(
                colour[0],
                colour[1],
                colour[2],
                stage.grade!,
                lut: lut,
                u: (px + 0.5) / targetWidth,
                v: (py + 0.5) / targetHeight,
                pixelX: px,
                pixelY: py,
                frameWidth: targetWidth.toDouble(),
                frameHeight: targetHeight.toDouble(),
              )
            : applyColourStageRgb(
                colour[0],
                colour[1],
                colour[2],
                stage.params,
              );
        // Adjustment-layer opacity: mix the graded composite over
        // the ungraded one, the split/blend export compiles.
        final opacity = stage.gradeOpacity.clamp(0.0, 1.0).toDouble();
        colour = opacity >= 1
            ? graded
            : [
                for (var c = 0; c < 3; c++)
                  colour[c] + (graded[c] - colour[c]) * opacity,
              ];
      }
      assert(seenPre == program.preStageCount);
      // Canvas frame border over the composited picture (the
      // export drawbox, same thickness rule).
      if (program.frameStyle != CanvasFrameStyle.none &&
          program.frameWidthFraction > 0) {
        final t = math.max(
          1,
          (program.frameWidthFraction * math.min(targetWidth, targetHeight))
              .round(),
        );
        bool onBorder(int inset, int thickness) =>
            px >= inset &&
            py >= inset &&
            px < targetWidth - inset &&
            py < targetHeight - inset &&
            (px < inset + thickness ||
                py < inset + thickness ||
                px >= targetWidth - inset - thickness ||
                py >= targetHeight - inset - thickness);
        if (onBorder(0, t) ||
            (program.frameStyle == CanvasFrameStyle.double &&
                onBorder(t * 2, math.max(1, t ~/ 2)))) {
          colour = List<double>.of(program.frameRgb);
        }
      }
      final i = (py * targetWidth + px) * 4;
      out[i] = (colour[0].clamp(0.0, 1.0) * 255).round();
      out[i + 1] = (colour[1].clamp(0.0, 1.0) * 255).round();
      out[i + 2] = (colour[2].clamp(0.0, 1.0) * 255).round();
      out[i + 3] = 255;
    }
  }
  return RgbaImage(targetWidth, targetHeight, out);
}

/// Structural validation of the shader source, for headless compile
/// tests: required uniforms declared exactly once and in float-slot
/// order, sampler present, `main` present, braces balanced, no
/// legacy `texture2D`. Real GLSL compilation is proven by the app
/// build (impellerc) and the app shader-load test; this catches
/// Dart/shader drift in the pure-Dart package CI.
List<String> validateShaderSource(String source) {
  final problems = <String>[];
  const expectedUniforms = [
    'uniform vec2 uSize;',
    'uniform vec2 uTextureSize;',
    'uniform vec4 uBackground;',
    'uniform vec4 uCrop;',
    'uniform vec4 uGeometry;',
    'uniform vec4 uControl;',
    'uniform vec2 uOffset;',
    'uniform vec4 uFrame;',
    'uniform vec4 uStage0A;',
    'uniform vec4 uStage0B;',
    'uniform vec4 uStage1A;',
    'uniform vec4 uStage1B;',
    'uniform vec4 uStage2A;',
    'uniform vec4 uStage2B;',
    'uniform vec4 uStage3A;',
    'uniform vec4 uStage3B;',
    'uniform vec4 uStage4A;',
    'uniform vec4 uStage4B;',
    'uniform vec4 uStage5A;',
    'uniform vec4 uStage5B;',
    'uniform vec4 uStage6A;',
    'uniform vec4 uStage6B;',
    'uniform vec4 uStage7A;',
    'uniform vec4 uStage7B;',
    'uniform vec4 uSpatial;',
    'uniform vec4 uMaskA;',
    'uniform vec4 uMaskB;',
    'uniform vec4 uMaskC;',
    'uniform vec4 uChromaA;',
    'uniform vec4 uChromaB;',
    'uniform sampler2D uTexture;',
  ];
  var lastIndex = -1;
  for (final declaration in expectedUniforms) {
    final first = source.indexOf(declaration);
    if (first < 0) {
      problems.add('missing declaration: $declaration');
      continue;
    }
    if (source.indexOf(declaration, first + 1) >= 0) {
      problems.add('duplicate declaration: $declaration');
    }
    if (first < lastIndex) {
      problems.add('declaration out of float-slot order: $declaration');
    }
    lastIndex = first;
  }
  if (!source.contains('#version 460 core')) {
    problems.add('missing #version 460 core (Flutter shader dialect)');
  }
  if (!source.contains('#include <flutter/runtime_effect.glsl>')) {
    problems.add('missing flutter/runtime_effect.glsl include');
  }
  if (!source.contains('void main()')) {
    problems.add('missing void main()');
  }
  if (!source.contains('FlutterFragCoord()')) {
    problems.add('missing FlutterFragCoord()');
  }
  if (source.contains('texture2D')) {
    problems.add('legacy texture2D must not be used');
  }
  var depth = 0;
  for (final char in source.split('')) {
    if (char == '{') depth++;
    if (char == '}') depth--;
    if (depth < 0) {
      problems.add('unbalanced braces (extra closing brace)');
      break;
    }
  }
  if (depth != 0) {
    problems.add('unbalanced braces (depth $depth at end)');
  }
  return problems;
}
