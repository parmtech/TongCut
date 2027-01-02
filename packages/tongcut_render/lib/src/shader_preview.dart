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
/// Preview parity slice 9 (shader depth): the advanced grade
/// (exposure/highlights/shadows/temperature/tint/fade, HSL,
/// curves, wheels, `.cube` LUT) is live in the shader. Every
/// point-operation stage group (pre-transform clip stages,
/// post-transform range/adjustment stages) composes in Dart in
/// export order and bakes into a 49^3 lattice texture (slice F: 33^3 -> 49^3
/// because the colorbalance pl=1 grey discontinuity needs the
/// finer lattice; bake mean error on the extreme test grade
/// 3.43 -> 2.17/255)
/// ([BakedGradeLut]) the shader samples trilinearly, so HSL /
/// curves / wheels / LUT / adjustment opacity all preview live
/// with the identical point math the CPU reference applies;
/// only lattice interpolation (measured, docs/PREVIEW_PARITY.md)
/// separates shader from CPU reference. Spatial grade parts
/// stay uniforms: vignette, sharpen, and grain (per-channel
/// uniform hash noise at the measured FFmpeg `noise` amplitude;
/// the pattern is a different sample of the same temporal
/// distribution, stated in warnings). Canvas blur/image
/// backgrounds, green/blue despill incl. expand (exact point
/// formulas, slice A),
/// and bilateral denoise (labelled `nlmeans` approximation,
/// measured) are shader-carried. Range effects and adjustment
/// layers additionally run through a whole-frame post pass
/// ([wholeFrameShaderSource], `ui.ImageFilter.shader`) over the
/// composited stage including overlay/text layers, matching
/// export; without Impeller they apply over the base frame
/// only, labelled in the app.
///
/// Honest limits (unsupported -> labelled FFmpeg graph-still
/// fallback in the app, never silently dropped or faked):
/// - A grade LUT whose parsed `.cube` data was not supplied,
///   or a canvas image background whose image was not supplied:
///   preview refuses rather than showing the ungraded frame.
/// - Text overlay nodes: final text shaping/rasterization is the S9
///   text engine; the shader does not draw text.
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
uniform vec4 uChromaC;
uniform vec4 uGrade;
uniform vec4 uGradeB;
uniform vec4 uDenoise;
uniform vec4 uCanvasBg;
uniform vec4 uCanvasBgB;
uniform sampler2D uTex0Source;
uniform sampler2D uTex1PreLut;
uniform sampler2D uTex2PostLut;
uniform sampler2D uTex3Background;
uniform sampler2D uTex4MaskAlpha;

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

// Baked grade LUT sample. The Dart side bakes the composed
// point-operation grade (adjustment / HSL / curves / wheels /
// .cube LUT, in export order) into a size^3 lattice packed as a
// (size*size) x size strip: x = blueSlice*size + red, y = green.
// Hardware bilinear interpolates red/green inside a slice; blue
// mixes the two neighbouring slices. uGradeB.w is the lattice
// size. Interpolation error vs the exact point math is measured
// in docs/PREVIEW_PARITY.md.
vec3 samplePreLut(vec3 rgb) {
  float size = uGradeB.w;
  vec3 scaled = clamp(rgb, 0.0, 1.0) * (size - 1.0);
  float b0 = floor(scaled.b);
  float bf = scaled.b - b0;
  float b1 = min(b0 + 1.0, size - 1.0);
  vec2 uv0 = vec2((b0 * size + scaled.r + 0.5) / (size * size),
      (scaled.g + 0.5) / size);
  vec2 uv1 = vec2((b1 * size + scaled.r + 0.5) / (size * size),
      (scaled.g + 0.5) / size);
  return mix(texture(uTex1PreLut, uv0).rgb, texture(uTex1PreLut, uv1).rgb, bf);
}

vec3 samplePostLut(vec3 rgb) {
  float size = uGradeB.w;
  vec3 scaled = clamp(rgb, 0.0, 1.0) * (size - 1.0);
  float b0 = floor(scaled.b);
  float bf = scaled.b - b0;
  float b1 = min(b0 + 1.0, size - 1.0);
  vec2 uv0 = vec2((b0 * size + scaled.r + 0.5) / (size * size),
      (scaled.g + 0.5) / size);
  vec2 uv1 = vec2((b1 * size + scaled.r + 0.5) / (size * size),
      (scaled.g + 0.5) / size);
  return mix(texture(uTex2PostLut, uv0).rgb, texture(uTex2PostLut, uv1).rgb, bf);
}

// YUV-plane hash grain (slice F model below). Export grain
// is temporal FFmpeg noise (alls=round(grain*0.6):allf=t+u);
// parity tool grain50Stats budgets per-channel std. Pattern
// is a different sample of the
// same distribution (changes with playhead seed, as export's
// changes every frame). Integer-hash grain identical to the
// CPU reference was tried slice A and impellerc's SkSL
// backend crashes/invalidates on uint/bitwise ops, so the
// shader keeps the sin hash; CPU pattern differs, amplitude
// and distribution match.
float grainHash(vec2 pixel, float seed) {
  float base = dot(pixel, vec2(127.1, 311.7)) + seed * 17.13;
  return fract(sin(base) * 43758.5453) * 2.0 - 1.0;
}

// Export grain is YUV-plane noise: uniform +-alls/2 on each
// Y/U/V plane (U/V at half resolution in yuv420p), converted
// to RGB with limited-range coefficients. Slice F: that
// predicts per-channel std R/G/B = 17.1/12.7/20.2 at alls=30,
// exactly the measured values; independent per-RGB-channel
// noise (the old model) matched only the aggregate. The
// caller multiplies by amplitude alls/255, so this returns
// 0.5 * (1.164*Y + 1.596*V, 1.164*Y - 0.392*U - 0.813*V,
// 1.164*Y + 2.017*U) with Y/U/V uniform hash in -1..1.
vec3 grainNoise(vec2 pixel, float seed) {
  float yn = grainHash(pixel, seed);
  vec2 halfPixel = floor(pixel * 0.5);
  float un = grainHash(halfPixel, seed + 74.7);
  float vn = grainHash(halfPixel, seed + 149.4);
  return 0.5 * vec3(
      1.164 * yn + 1.596 * vn,
      1.164 * yn - 0.392 * un - 0.813 * vn,
      1.164 * yn + 2.017 * un);
}

// FFmpeg despill exact point model (slice A, measured on a
// 400-colour grid vs FFmpeg 9.1: mean abs diff <= 0.14/255,
// max 1/255 for green/blue x mix/expand). Despill only ever
// lowers the green channel. uChromaC = (type, expand, 0, 0),
// type 0 = green screen, 1 = blue screen:
//   green: g' = min(g, mix*r + (1-mix)*(1-expand)*b)
//   blue:  g' = clamp(min(g, mix*r +
//              ((2-mix) - expand*(1-mix))*g - b), 0, 1)
vec3 despill(vec3 rgb, float mixAmount) {
  float limit;
  if (uChromaC.x < 0.5) {
    limit = mixAmount * rgb.r +
        (1.0 - mixAmount) * (1.0 - uChromaC.y) * rgb.b;
  } else {
    limit = mixAmount * rgb.r +
        ((2.0 - mixAmount) - uChromaC.y * (1.0 - mixAmount)) * rgb.g -
        rgb.b;
  }
  return vec3(rgb.r, clamp(min(rgb.g, limit), 0.0, 1.0), rgb.b);
}

// Staged clip colour at a texture coordinate: pre-transform
// colour stages over the sampled texel, as in main(). When the
// pre group is baked (uGrade.x), the stage uniforms are
// identity and the baked LUT carries the whole group.
vec3 stagedColour(vec2 sampleUv, float preStages) {
  vec3 rgb = applyStages(texture(uTex0Source, sampleUv).rgb, 0.0, preStages);
  if (uGrade.x > 0.5) {
    rgb = samplePreLut(rgb);
  }
  return rgb;
}

// Bilateral denoise approximation of export nlmeans: 13x13
// taps at one-texel steps, spatial sigma 4 texels, range sigma
// uDenoise.y, blended by uDenoise.x (refit slice A). Strength
// mapping and measured diff vs nlmeans are in
// docs/PREVIEW_PARITY.md; labelled approximation, not nlmeans.
vec3 bilateralStaged(vec2 sampleUv, float preStages, vec3 centre) {
  vec2 stepUv = 1.0 / uTextureSize;
  vec2 inset = 0.5 / uTextureSize;
  vec2 lo = uCrop.xy + inset;
  vec2 hi = uCrop.xy + uCrop.zw - inset;
  vec3 sum = vec3(0.0);
  float weightSum = 0.0;
  for (int j = -6; j <= 6; j++) {
    for (int i = -6; i <= 6; i++) {
      vec2 tapUv = clamp(
          sampleUv + vec2(float(i), float(j)) * stepUv, lo, hi);
      vec3 tap = stagedColour(tapUv, preStages);
      vec3 d = tap - centre;
      float w = exp(-float(i * i + j * j) / 32.0) *
          exp(-dot(d, d) / (6.0 * uDenoise.y * uDenoise.y));
      sum += w * tap;
      weightSum += w;
    }
  }
  return mix(centre, sum / weightSum, uDenoise.x);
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
// angleRadians); type 1=linear, 2=circle, 3=rect, 4=baked
// polygon/brush alpha texture (uTex4MaskAlpha). uMaskB =
// (centreX, centreY, p1, p2): linear p1=position, circle
// p=radii, rect p=(width, height). uMaskC.x = corner radius.
// Signed-distance + smoothstep feather identical to
// tongcut_colour Mask.evaluateAlpha / the export geq alpha.
float maskAlpha(vec2 uv) {
  float type = uMaskA.x;
  if (type < 0.5) {
    return 1.0;
  }
  if (type > 3.5) {
    // Baked polygon/brush mask alpha (slice F): Dart bakes
    // Mask.evaluateAlpha into a texture the shader samples,
    // so custom-shape/brush masks preview live on GPU instead
    // of routing to the CPU/graph still.
    return texture(uTex4MaskAlpha, uv).a;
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

// Chroma-key alpha. uChromaA = (keyRgb, similarity),
// uChromaB = (blend, enabled, despillMix, despillEnabled).
// Distance is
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

// Canvas background at canvas uv. uCanvasBg = (kind, blurSigma
// in canvas pixels, dim, 0); kind 0=colour, 1=blurred cover
// fill from the source frame, 2=cover image. uCanvasBgB maps
// canvas uv to the background source uv (cover scale/offset,
// computed in Dart from the source/background aspect). Blur
// taps are the same 13x13 Gaussian as the clip blur, stepped
// in canvas pixels through the cover mapping, approximating
// export scale-cover -> crop -> gblur -> dim.
vec3 canvasBackground(vec2 uv) {
  float kind = uCanvasBg.x;
  if (kind < 0.5) {
    return uBackground.rgb;
  }
  vec2 bgUv = uCanvasBgB.zw + uv * uCanvasBgB.xy;
  vec3 bg;
  if (kind < 1.5) {
    float sigma = uCanvasBg.y;
    if (sigma <= 0.01) {
      bg = texture(uTex0Source, clamp(bgUv, 0.0, 1.0)).rgb;
    } else {
      vec2 stepUv = (sigma * 0.5) / uSize * uCanvasBgB.xy;
      vec3 sum = vec3(0.0);
      float weightSum = 0.0;
      for (int j = -6; j <= 6; j++) {
        for (int i = -6; i <= 6; i++) {
          float w = exp(-float(i * i + j * j) / 8.0);
          vec2 tapUv = clamp(
              bgUv + vec2(float(i), float(j)) * stepUv, 0.0, 1.0);
          sum += w * texture(uTex0Source, tapUv).rgb;
          weightSum += w;
        }
      }
      bg = sum / weightSum;
    }
  } else {
    bg = texture(uTex3Background, clamp(bgUv, 0.0, 1.0)).rgb;
  }
  return bg * (1.0 - uCanvasBg.z);
}

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  float opacity = uControl.x;
  float preStages = uControl.y;
  float totalStages = uControl.z;
  vec3 background = canvasBackground(uv);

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
    vec4 texel = texture(uTex0Source, sampleUv);
    vec3 centre = applyStages(texel.rgb, 0.0, preStages);
    if (uGrade.x > 0.5) {
      centre = samplePreLut(centre);
    }
    // Blur (per-clip gblur / range blur) over staged neighbours;
    // sharpen is luma unsharp against a sigma=1 Gaussian
    // (uSpatial.y amount, uSpatial.w sigma in texture pixels),
    // matching export unsharp lx=5:la=amount:ca=0 in effect.
    vec3 fg = uSpatial.x > 0.01
        ? gaussianStaged(sampleUv, uSpatial.x, preStages)
        : centre;
    if (uDenoise.w > 0.5 && uSpatial.x <= 0.01) {
      fg = bilateralStaged(sampleUv, preStages, centre);
    }
    if (uSpatial.y != 0.0) {
      vec3 blurred =
          gaussianStaged(sampleUv, max(uSpatial.w, 0.01), preStages);
      float delta = uSpatial.y * (luma601(centre) - luma601(blurred));
      fg = clamp(fg + delta, 0.0, 1.0);
    }
    fg = applyVignette(fg, vignetteFactor(frameUv));
    if (uGrade.z > 0.0) {
      fg = clamp(
          fg + grainNoise(FlutterFragCoord().xy, uGradeB.x) * uGrade.z,
          0.0, 1.0);
    }
    float keyAlpha = chromaAlpha(fg);
    if (uChromaB.w > 0.5) {
      fg = despill(fg, uChromaB.z);
    }
    float alpha = clamp(
        texel.a * opacity * maskAlpha(uv) * keyAlpha, 0.0, 1.0);
    colour = mix(background, fg, alpha);
  }
  colour = applyStages(colour, preStages, totalStages);
  if (uGrade.y > 0.5) {
    colour = samplePostLut(colour);
  }
  // Post-transform grade vignette (adjustment layer / post
  // grade) over the composited canvas, uGradeB.y signed angle.
  if (uGradeB.y != 0.0) {
    vec2 d = (uv - 0.5) * uSize;
    float corner = length(uSize * 0.5);
    float t = corner > 0.0 ? length(d) / corner : 0.0;
    float c = cos(abs(uGradeB.y) * t);
    float f = c * c * c * c;
    colour = applyVignette(
        colour, uGradeB.y > 0.0 ? f : 1.0 / max(f, 0.05));
  }
  if (uGrade.w > 0.0) {
    colour = clamp(
        colour +
            grainNoise(FlutterFragCoord().xy, uGradeB.x + 31.7) * uGrade.w,
        0.0, 1.0);
  }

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

/// Asset path of the whole-frame post shader inside the app.
/// The file content must equal [wholeFrameShaderSource]
/// (asserted by an app test).
const String wholeFrameShaderAssetPath = 'shaders/tongcut_wholeframe.frag';

/// Whole-frame post shader: range blur/denoise/preset and
/// adjustment-layer grade/vignette/sharpen/grain over the
/// composited stage, via `ui.ImageFilter.shader` (Impeller).
/// First uniform is the engine-set input size, first sampler
/// the engine-set stage image, second sampler the baked post
/// grade LUT. Uniform layout after uSize: uControl(4)
/// uPost(4) uDenoise(4) = 14 floats total.
const String wholeFrameShaderSource = '''
#version 460 core
#include <flutter/runtime_effect.glsl>

// Whole-frame post pass (preview parity slice 9): range effects
// and adjustment layers applied over the composited stage
// (base clip + transition + overlay/text layers), matching
// export, where those filters run over the whole finished
// frame. Used through ui.ImageFilter.shader + ImageFiltered,
// so the first uniform is the engine-set input size and the
// first sampler is the engine-set stage image; the baked post
// grade LUT is the second sampler (same strip layout as
// tongcut_preview.frag). Impeller only; on other backends the
// app keeps the labelled base-frame preview instead.
//
// uControl = (rangeBlurSigmaPx, grainAmplitude, grainSeed,
// postLutOn); uPost = (vignetteAngle, sharpnessAmount,
// sharpenSigmaPx, lutSize); uDenoise = (blend, rangeSigma,
// enabled, 0). Sigmas are in stage pixels (Dart scales from
// export-canvas pixels).
uniform vec2 uSize;
uniform vec4 uControl;
uniform vec4 uPost;
uniform vec4 uDenoise;
uniform sampler2D uTex0Stage;
uniform sampler2D uTex1PostLut;

layout(location = 0) out vec4 fragColor;

vec3 sampleGradeLut(vec3 rgb) {
  float size = uPost.w;
  vec3 scaled = clamp(rgb, 0.0, 1.0) * (size - 1.0);
  float b0 = floor(scaled.b);
  float bf = scaled.b - b0;
  float b1 = min(b0 + 1.0, size - 1.0);
  vec2 uv0 = vec2((b0 * size + scaled.r + 0.5) / (size * size),
      (scaled.g + 0.5) / size);
  vec2 uv1 = vec2((b1 * size + scaled.r + 0.5) / (size * size),
      (scaled.g + 0.5) / size);
  return mix(texture(uTex1PostLut, uv0).rgb, texture(uTex1PostLut, uv1).rgb, bf);
}

vec3 gaussianInput(vec2 uv, float sigma) {
  vec2 stepUv = (sigma * 0.5) / uSize;
  vec3 sum = vec3(0.0);
  float weightSum = 0.0;
  for (int j = -6; j <= 6; j++) {
    for (int i = -6; i <= 6; i++) {
      float w = exp(-float(i * i + j * j) / 8.0);
      vec2 tapUv = clamp(
          uv + vec2(float(i), float(j)) * stepUv, 0.0, 1.0);
      sum += w * texture(uTex0Stage, tapUv).rgb;
      weightSum += w;
    }
  }
  return sum / weightSum;
}

vec3 bilateralInput(vec2 uv, vec3 centre) {
  vec2 stepUv = 1.0 / uSize;
  vec3 sum = vec3(0.0);
  float weightSum = 0.0;
  for (int j = -6; j <= 6; j++) {
    for (int i = -6; i <= 6; i++) {
      vec2 tapUv = clamp(
          uv + vec2(float(i), float(j)) * stepUv, 0.0, 1.0);
      vec3 tap = texture(uTex0Stage, tapUv).rgb;
      vec3 d = tap - centre;
      float w = exp(-float(i * i + j * j) / 32.0) *
          exp(-dot(d, d) / (6.0 * uDenoise.y * uDenoise.y));
      sum += w * tap;
      weightSum += w;
    }
  }
  return mix(centre, sum / weightSum, uDenoise.x);
}

float luma601(vec3 rgb) {
  return 0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b;
}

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

// Sin-hash grain at the measured FFmpeg noise amplitude
// (see base shader note: SkSL backend rejects integer hash).
float grainHash(vec2 pixel, float seed) {
  float base = dot(pixel, vec2(127.1, 311.7)) + seed * 17.13;
  return fract(sin(base) * 43758.5453) * 2.0 - 1.0;
}

// Export grain is YUV-plane noise: uniform +-alls/2 on each
// Y/U/V plane (U/V at half resolution in yuv420p), converted
// to RGB with limited-range coefficients. Slice F: that
// predicts per-channel std R/G/B = 17.1/12.7/20.2 at alls=30,
// exactly the measured values; independent per-RGB-channel
// noise (the old model) matched only the aggregate. The
// caller multiplies by amplitude alls/255, so this returns
// 0.5 * (1.164*Y + 1.596*V, 1.164*Y - 0.392*U - 0.813*V,
// 1.164*Y + 2.017*U) with Y/U/V uniform hash in -1..1.
vec3 grainNoise(vec2 pixel, float seed) {
  float yn = grainHash(pixel, seed);
  vec2 halfPixel = floor(pixel * 0.5);
  float un = grainHash(halfPixel, seed + 74.7);
  float vn = grainHash(halfPixel, seed + 149.4);
  return 0.5 * vec3(
      1.164 * yn + 1.596 * vn,
      1.164 * yn - 0.392 * un - 0.813 * vn,
      1.164 * yn + 2.017 * un);
}

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  // Impeller OpenGL(ES) backend flips the filter input.
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  vec4 texel = texture(uTex0Stage, uv);
  vec3 colour = texel.rgb;
  if (uDenoise.z > 0.5) {
    colour = bilateralInput(uv, colour);
  }
  if (uControl.x > 0.01) {
    colour = gaussianInput(uv, uControl.x);
  }
  if (uPost.y != 0.0) {
    vec3 blurred = gaussianInput(uv, max(uPost.z, 0.01));
    float delta = uPost.y * (luma601(texel.rgb) - luma601(blurred));
    colour = clamp(colour + delta, 0.0, 1.0);
  }
  if (uControl.w > 0.5) {
    colour = sampleGradeLut(colour);
  }
  if (uPost.x != 0.0) {
    vec2 d = (uv - 0.5) * uSize;
    float corner = length(uSize * 0.5);
    float t = corner > 0.0 ? length(d) / corner : 0.0;
    float c = cos(abs(uPost.x) * t);
    float f = c * c * c * c;
    colour = applyVignette(colour, uPost.x > 0.0 ? f : 1.0 / max(f, 0.05));
  }
  if (uControl.y > 0.0) {
    colour = clamp(
        colour + grainNoise(FlutterFragCoord().xy, uControl.z) * uControl.y,
        0.0, 1.0);
  }
  fragColor = vec4(colour, texel.a);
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
  /// [params] carries its basic brightness/contrast/saturation
  /// part for the stage uniforms; advanced point parts bake
  /// into the group LUT and spatial parts ride uniforms.
  final ColourGradeNode? grade;

  /// True when the shader carries this grade (point parts via
  /// the baked group LUT or basic uniforms, spatial parts via
  /// vignette/sharpen/grain uniforms). Always true for grades
  /// the builder resolved; kept for stage inspection.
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
/// chroma (+ despill) per pixel, and the range/adjustment
/// post group either over the base composite or, when the app
/// enables the whole-frame pass, over the composited stage
/// including overlay/text layers exactly as export does.
/// One adjustment layer active at the playhead: the full grade
/// it carries plus its opacity. Export composites it over every
/// track below it in track order with a split/blend fragment
/// gated to the layer's range; preview bakes it (opacity mix
/// included) into the post grade LUT.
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
    this.rangeDenoiseStrength = 6,
    this.adjustmentLayers = const [],
    this.adjustmentUnreadable = false,
  });

  final colour.Mask? mask;
  final colour.ChromaKey? chromaKey;

  /// Range-effect `gblur` sigma in export-canvas pixels.
  final double rangeBlurSigma;

  /// Range-effect filter preset applied post-transform.
  final FilterPreset? rangePreset;

  /// Range-effect denoise (`nlmeans` strength
  /// [rangeDenoiseStrength]): previewed with the labelled
  /// bilateral approximation (measured vs `nlmeans`).
  final bool rangeDenoise;
  final double rangeDenoiseStrength;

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
    this.maskAlphaBaked,
    this.chromaKey,
    this.blurSigma = 0,
    this.rangeBlurSigma = 0,
    this.vignetteAngle = 0,
    this.sharpnessAmount = 0,
    this.canvasWidth = 0,
    this.canvasHeight = 0,
    this.preLut,
    this.postLut,
    this.preGrainAmplitude = 0,
    this.postGrainAmplitude = 0,
    this.grainSeed = 0,
    this.postVignetteAngle = 0,
    this.postSharpnessAmount = 0,
    this.denoiseStrength = 0,
    this.rangeDenoiseStrength = 0,
    this.canvasBackgroundKind = CanvasBackgroundKind.colour,
    this.canvasBlurSigma = 0,
    this.canvasDim = 0,
    this.backgroundImageWidth = 0,
    this.backgroundImageHeight = 0,
    this.wholeFramePost = false,
    this.wholeFrame,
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

  /// Baked alpha texture for polygon/brush masks (shader mask
  /// type 4, slice F); null for SDF masks / no mask.
  final BakedMaskAlpha? maskAlphaBaked;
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

  /// Baked point-operation grade for the pre-transform stage
  /// group, when that group carries an advanced grade (or more
  /// stages than the uniforms hold); null = stage uniforms.
  final BakedGradeLut? preLut;

  /// Same for the post-transform group (range preset +
  /// adjustment layers + post grades). When [wholeFramePost]
  /// the whole-frame pass applies it and the base shader skips
  /// it; otherwise the base shader applies it over the base
  /// composite (overlay/text above are not post-graded —
  /// labelled in the app).
  final BakedGradeLut? postLut;

  /// Grade grain uniform-noise amplitude (0..1) before/after
  /// compositing, at the measured FFmpeg `noise` amplitude.
  final double preGrainAmplitude;
  final double postGrainAmplitude;

  /// Grain pattern seed (playhead-derived; export's temporal
  /// pattern changes every frame, preview's with the playhead).
  final double grainSeed;

  /// Post-transform grade vignette angle / unsharp amount
  /// (adjustment layer or post grade). Post sharpen needs the
  /// whole-frame pass; without it the program is unsupported.
  final double postVignetteAngle;
  final double postSharpnessAmount;

  /// Per-clip denoise (`nlmeans`) strength, 0 = none, previewed
  /// with the labelled bilateral approximation.
  final double denoiseStrength;

  /// Range-effect denoise strength, 0 = none.
  final double rangeDenoiseStrength;

  /// Canvas background the shader draws behind the clip.
  final CanvasBackgroundKind canvasBackgroundKind;
  final double canvasBlurSigma;
  final double canvasDim;

  /// Supplied canvas background image size (0 = not supplied).
  final int backgroundImageWidth;
  final int backgroundImageHeight;

  /// True when the app runs the whole-frame post pass, so the
  /// base shader must skip the post group (range blur/denoise,
  /// post LUT, post vignette/grain).
  final bool wholeFramePost;

  /// Whole-frame post program (range/adjustment over the
  /// composited stage), or null when no post effect is active.
  final WholeFramePreviewProgram? wholeFrame;

  bool get supported => unsupportedReasons.isEmpty;

  /// True when the only reasons the GPU shader cannot honour
  /// this graph are ones the CPU reference applies in full
  /// (custom-shape/brush mask alpha), so the CPU still-frame
  /// preview is a faithful route instead of the unsupported
  /// panel. Advanced grades are shader-carried via the baked
  /// LUT and no longer need this route.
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
  /// uMaskC(4) uChromaA(4) uChromaB(4) uChromaC(4) uGrade(4)
  /// uGradeB(4) uDenoise(4) uCanvasBg(4) uCanvasBgB(4) = 138
  /// floats. uChromaC = (despill type 0 green / 1 blue,
  /// despill expand, 0, 0).
  /// Samplers: 0 source, 1 pre grade LUT, 2 post grade LUT,
  /// 3 canvas background image (names carry the index:
  /// impellerc assigns sampler indices alphabetically).
  /// uControl.w packs flip code (1=h, 2=v, 3=both) + frame
  /// style index x4. uSpatial = (combined blur sigma in texture
  /// pixels, unsharp amount, signed vignette angle, unsharp
  /// sigma in texture pixels). uGrade = (preLutOn, postLutOn,
  /// preGrainAmplitude, postGrainAmplitude); uGradeB =
  /// (grainSeed, postVignetteAngle, postSharpnessAmount,
  /// lutSize); uDenoise = (bilateral blend, range sigma,
  /// reserved, enabled); uCanvasBg = (kind, blur sigma in
  /// target pixels, dim, 0); uCanvasBgB = cover scale/offset
  /// mapping canvas uv to background source uv. Stage uniforms
  /// of a baked group are identity (the LUT carries it), and
  /// the post group is zeroed when the whole-frame pass owns
  /// it.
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
      final baked = i < stages.length &&
          (stages[i].beforeTransform ? preLut != null : postLut != null);
      if (i < stages.length && !baked) {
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
    final rangeTexPx = wholeFramePost || canvasWidth <= 0
        ? 0.0
        : rangeBlurSigma * textureWidth / canvasWidth;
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
        // Custom polygon / brush cutout: baked alpha texture
        // (type 4, slice F).
        colour.PolygonMask() || colour.BrushMask() => (
            4.0,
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
      floats.addAll(List<double>.filled(12, 0));
    } else {
      final despillOn = chroma.spill > 0 && chroma.resolvedSpillType != null;
      floats.addAll([
        chroma.keyColor.r / 255.0,
        chroma.keyColor.g / 255.0,
        chroma.keyColor.b / 255.0,
        chroma.similarity,
        chroma.blend,
        1.0,
        despillOn ? chroma.spill : 0.0,
        despillOn ? 1.0 : 0.0,
        chroma.resolvedSpillType == colour.SpillType.blue ? 1.0 : 0.0,
        chroma.spillExpand,
        0.0,
        0.0,
      ]);
    }
    // Grade LUT / grain / post spatial uniforms. The post
    // group is zeroed when the whole-frame pass applies it.
    floats.addAll([
      preLut != null ? 1.0 : 0.0,
      !wholeFramePost && postLut != null ? 1.0 : 0.0,
      preGrainAmplitude,
      wholeFramePost ? 0.0 : postGrainAmplitude,
      grainSeed,
      wholeFramePost ? 0.0 : postVignetteAngle,
      postSharpnessAmount,
      bakedGradeLutSize.toDouble(),
    ]);
    // Bilateral denoise model for the per-clip denoise node
    // (range denoise joins it when there is no whole-frame
    // pass: over the clip only, labelled in the app).
    final denoise = denoiseModelFor(
      denoiseStrength > 0
          ? denoiseStrength
          : (wholeFramePost ? 0 : rangeDenoiseStrength),
    );
    floats.addAll([
      denoise.blend,
      denoise.rangeSigma,
      0.0,
      denoise.blend > 0 ? 1.0 : 0.0,
    ]);
    // Canvas background: cover mapping from canvas uv to the
    // background source uv. Blur fill reads the source frame
    // (cropped frame aspect); image fill reads the supplied
    // background image at its own aspect.
    final bgKind = switch (canvasBackgroundKind) {
      CanvasBackgroundKind.colour => 0.0,
      CanvasBackgroundKind.blur => 1.0,
      CanvasBackgroundKind.image => 2.0,
    };
    var coverScaleU = 1.0;
    var coverScaleV = 1.0;
    if (canvasBackgroundKind == CanvasBackgroundKind.blur) {
      // Cover: the cropped frame scaled to cover the canvas;
      // the visible window is the centred sub-rect of the crop.
      final canvasAspect = targetWidth / targetHeight;
      final visibleW =
          frameAspect > canvasAspect ? canvasAspect / frameAspect : 1.0;
      final visibleH =
          frameAspect > canvasAspect ? 1.0 : frameAspect / canvasAspect;
      coverScaleU = cropWidth * visibleW;
      coverScaleV = cropHeight * visibleH;
      floats.addAll([
        bgKind,
        canvasWidth > 0
            ? canvasBlurSigma * targetWidth / canvasWidth
            : canvasBlurSigma,
        canvasDim,
        0.0,
        coverScaleU,
        coverScaleV,
        cropLeft + (cropWidth - coverScaleU) / 2,
        cropTop + (cropHeight - coverScaleV) / 2,
      ]);
    } else if (canvasBackgroundKind == CanvasBackgroundKind.image &&
        backgroundImageWidth > 0 &&
        backgroundImageHeight > 0) {
      final canvasAspect = targetWidth / targetHeight;
      final imageAspect = backgroundImageWidth / backgroundImageHeight;
      coverScaleU =
          imageAspect > canvasAspect ? canvasAspect / imageAspect : 1.0;
      coverScaleV =
          imageAspect > canvasAspect ? 1.0 : imageAspect / canvasAspect;
      floats.addAll([
        bgKind,
        0.0,
        canvasDim,
        0.0,
        coverScaleU,
        coverScaleV,
        (1 - coverScaleU) / 2,
        (1 - coverScaleV) / 2,
      ]);
    } else {
      floats.addAll([bgKind, 0.0, canvasDim, 0.0, 1.0, 1.0, 0.0, 0.0]);
    }
    return floats;
  }
}

/// Total float uniforms the shader declares (see layout above).
const int gpuUniformFloatCount = 26 + maxGpuColourStages * 8 + 48;

/// Resolves [graph] for GPU preview.
///
/// Throws [RenderValidationException] for an invalid graph (same as
/// export compilation — preview never silently fixes a bad graph).
/// A valid graph the shader cannot honour returns a program with
/// [GpuPreviewProgram.unsupportedReasons] instead of throwing, so the
/// UI can route to the fallback with the reasons on screen.
/// Baked grade LUT cache: baking is ~35k point evaluations,
/// far too much per widget build. Keyed by the stage group's
/// exact parameters (+ LUT object identity); bounded, cleared
/// wholesale when full (slider drags churn keys).
final Map<String, BakedGradeLut> _bakeCache = {};

GpuPreviewProgram buildGpuPreviewProgram(
  RenderGraph graph, {
  /// Clip-local timeline seconds the motion keyframes resolve at
  /// (the playhead). Export compiles the whole animation; preview
  /// shows the identical tracks evaluated at this instant. Also
  /// seeds the grain pattern.
  double timeSeconds = 0,

  /// Base-clip mask/chroma + active range effect (see
  /// [ShaderPreviewEffects]).
  ShaderPreviewEffects effects = const ShaderPreviewEffects(),

  /// Parsed `.cube` LUTs by path, for every grade (clip or
  /// adjustment layer) that carries one. A grade whose LUT data
  /// is missing here makes the program unsupported: preview
  /// refuses rather than showing the ungraded frame, and export
  /// refuses until the file is back.
  Map<String, colour.CubeLut> lutsByPath = const {},

  /// Canvas background image size when the canvas background is
  /// an image and the app has decoded it (the shader samples it
  /// as sampler 3). Zero = not supplied -> unsupported.
  int backgroundImageWidth = 0,
  int backgroundImageHeight = 0,

  /// True when the app runs the whole-frame post pass
  /// ([WholeFramePreviewProgram]) over the composited stage, so
  /// range/adjustment post effects grade overlay/text layers
  /// exactly as export does. False = post group over the base
  /// frame only (labelled in the app).
  bool wholeFramePost = false,
}) {
  final report = requireValid(graph);
  final unsupported = <String>[];
  final warnings = <String>[
    for (final warning in report.warnings) warning.toString(),
  ];

  final transformIndex = graph.nodes.indexWhere(
    (node) => node is TransformNode || node is MotionTransformNode,
  );
  // Canvas depth: crop/flip/quarter+fine rotation/zoom/pan, a
  // colour background, a blurred cover fill and a cover image
  // background all map onto the shader; canvas transform
  // combined with a transform/motion node does not.
  final canvas = graph.canvas;
  final needsCanvasStage = !canvas.transformIsIdentity ||
      canvas.backgroundKind != CanvasBackgroundKind.colour;
  if (canvas.backgroundKind == CanvasBackgroundKind.image &&
      (backgroundImageWidth <= 0 || backgroundImageHeight <= 0)) {
    unsupported.add(
      'canvas image background was not supplied to the preview; '
      'the FFmpeg graph still preview renders the identical '
      'graph instead',
    );
  }
  if (needsCanvasStage && transformIndex >= 0) {
    unsupported.add(
      'canvas transform combined with a transform/motion node is '
      'not reproduced by the GPU sampling model; the FFmpeg graph '
      'still preview renders the identical graph instead',
    );
  }

  var blurSigma = 0.0;
  var vignetteAngle = 0.0;
  var sharpnessAmount = 0.0;
  var postVignetteAngle = 0.0;
  var postSharpnessAmount = 0.0;
  var preGrainAmpSq = 0.0;
  var postGrainAmpSq = 0.0;
  var denoiseStrength = 0.0;
  final stages = <GpuColourStage>[];
  CropNode? crop;
  TransformNode? transform;
  MotionTransformNode? motionTransform;

  bool beforeTransform(int i) =>
      !needsCanvasStage && (transformIndex < 0 || i < transformIndex);

  // Spatial grade parts (vignette/sharpen/grain) accumulate as
  // uniforms on the side of the composite the grade sits;
  // point parts bake into the group LUT. Multiple carried
  // grades accumulate approximately (angles/amounts add, grain
  // amplitudes in quadrature); export applies them in order.
  void accumulateSpatial(ColourGradeNode grade, bool pre) {
    final adj = grade.adjustment;
    final angle = adj.vignette.sign * adj.vignette.abs() / 100 * math.pi / 2;
    final amp = grainAmplitudeFor(adj.grain);
    if (pre) {
      vignetteAngle += angle;
      sharpnessAmount += adj.sharpness / 50;
      preGrainAmpSq += amp * amp;
    } else {
      postVignetteAngle += angle;
      postSharpnessAmount += adj.sharpness / 50;
      postGrainAmpSq += amp * amp;
    }
  }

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
            beforeTransform: beforeTransform(i),
          ),
        );
      case FilterPresetNode():
        stages.add(
          GpuColourStage(
            nodeIndex: i,
            nodeType: node.type,
            params: node.resolvedParams,
            beforeTransform: beforeTransform(i),
          ),
        );
      case ColourGradeNode():
        final pre = beforeTransform(i);
        stages.add(
          GpuColourStage(
            nodeIndex: i,
            nodeType: node.type,
            params: node.basicParams,
            beforeTransform: pre,
            grade: node,
            gradeShaderCarried: true,
          ),
        );
        accumulateSpatial(node, pre);
        if (node.hasLut && !lutsByPath.containsKey(node.lutPath)) {
          unsupported.add(
            'colour grade LUT "${node.lutName ?? node.lutPath}" '
            'could not be read for preview; re-import it in '
            'Filters > LUT. Export will refuse until the LUT '
            'file is back',
          );
        }
      case BlurNode():
        if (node.sigma > 0) {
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
          denoiseStrength = math.max(denoiseStrength, node.strength);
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
  // the export timeline-enabled filter over the whole frame.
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
  // stacks them the other way). Opacity mixes inside the baked
  // post LUT, exactly the split/blend export compiles.
  if (effects.adjustmentUnreadable) {
    unsupported.add(
      'adjustment layer data is unreadable; export refuses it '
      'and preview cannot show the ungraded frame as the result',
    );
  }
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
    accumulateSpatial(layer.grade, false);
    if (layer.grade.hasLut && !lutsByPath.containsKey(layer.grade.lutPath)) {
      unsupported.add(
        'adjustment layer LUT '
        '"${layer.grade.lutName ?? layer.grade.lutPath}" could '
        'not be read for preview; export will refuse until the '
        'LUT file is back',
      );
    }
  }
  final rangeDenoiseStrength =
      effects.rangeDenoise ? effects.rangeDenoiseStrength : 0.0;
  final mask = effects.mask;
  // Polygon/brush masks bake to an alpha texture (slice F),
  // so they are shader-carried like the SDF masks.
  final maskAlphaBaked =
      (mask is colour.PolygonMask || mask is colour.BrushMask)
          ? bakeMaskAlpha(
              mask!,
              canvasWidth: graph.canvas.width,
              canvasHeight: graph.canvas.height,
            )
          : null;
  final chroma = effects.chromaKey;
  if (chroma != null && chroma.spill > 0) {
    if (chroma.resolvedSpillType == null) {
      unsupported.add(
        'chroma key despill requested but no spill type '
        'resolves for the key colour; export refuses this '
        'graph, preview cannot show it as applied',
      );
    }
    // Green/blue despill incl. expand > 0 is shader-carried with
    // the exact FFmpeg point model (slice A; see despillRgb).
  }
  if (postSharpnessAmount != 0 && !wholeFramePost) {
    unsupported.add(
      'adjustment/post grade sharpness needs the whole-frame '
      'post pass (Impeller); the FFmpeg graph still renders '
      'the identical export fragment instead',
    );
  }

  // Bake each stage group whose point operations the stage
  // uniforms cannot carry exactly: an advanced grade, an
  // adjustment layer (opacity mix), or more stages than the
  // uniforms hold. Basic-only groups keep the exact uniforms.
  bool groupNeedsBake(List<GpuColourStage> group) =>
      group.length > maxGpuColourStages ||
      group.any(
        (stage) =>
            stage.nodeType == 'adjustmentLayer' ||
            (stage.grade != null && stage.grade!.hasAdvancedPointParts),
      );
  final preStages = stages.where((stage) => stage.beforeTransform).toList();
  final postStages = stages.where((stage) => !stage.beforeTransform).toList();
  BakedGradeLut? bakeGroup(List<GpuColourStage> group) {
    if (!groupNeedsBake(group)) return null;
    final cacheKey = group
        .map(
          (stage) => '${stage.nodeType}:${stage.params.brightness},'
              '${stage.params.contrast},${stage.params.saturation},'
              '${stage.params.hueDegrees},${stage.params.hueSaturation}:'
              '${stage.grade?.toJson()}:${stage.gradeOpacity}:'
              '${stage.grade?.hasLut == true ? identityHashCode(lutsByPath[stage.grade!.lutPath]) : 0}',
        )
        .join('|');
    final cached = _bakeCache[cacheKey];
    if (cached != null) return cached;
    try {
      final baked = bakeGradeLut((r, g, b) {
        var rgb = [r, g, b];
        for (final stage in group) {
          final graded = stage.grade != null
              ? applyColourGradeRgb(
                  rgb[0],
                  rgb[1],
                  rgb[2],
                  stage.grade!,
                  lut: stage.grade!.hasLut
                      ? lutsByPath[stage.grade!.lutPath]
                      : null,
                  pointOnly: true,
                )
              : applyColourStageRgb(rgb[0], rgb[1], rgb[2], stage.params);
          final opacity = stage.gradeOpacity.clamp(0.0, 1.0).toDouble();
          rgb = opacity >= 1
              ? graded
              : [
                  for (var c = 0; c < 3; c++)
                    rgb[c] + (graded[c] - rgb[c]) * opacity,
                ];
        }
        return rgb;
      });
      if (_bakeCache.length > 16) _bakeCache.clear();
      _bakeCache[cacheKey] = baked;
      return baked;
    } on StateError {
      // Missing LUT data already recorded as unsupported above;
      // no bake, never an ungraded preview.
      return null;
    }
  }

  final preLut = bakeGroup(preStages);
  final postLut = bakeGroup(postStages);
  if (preStages.length > maxGpuColourStages && preLut == null ||
      postStages.length > maxGpuColourStages && postLut == null) {
    unsupported.add(
      'colour/filter stages exceed the shader capacity of '
      '$maxGpuColourStages and could not be baked; use the '
      'FFmpeg proxy preview',
    );
  }

  final preGrainAmplitude = math.sqrt(preGrainAmpSq);
  final postGrainAmplitude = math.sqrt(postGrainAmpSq);
  if (preGrainAmplitude > 0 || postGrainAmplitude > 0) {
    warnings.add(
      'grade grain previews as per-channel uniform hash noise '
      'at the measured FFmpeg noise amplitude; the pattern is '
      'a different sample of the same temporal distribution '
      'export re-rolls every frame',
    );
  }
  if (denoiseStrength > 0 || rangeDenoiseStrength > 0) {
    warnings.add(
      'denoise previews with a bilateral approximation of '
      'export nlmeans (measured diff in docs/PREVIEW_PARITY.md), '
      'labelled in the UI',
    );
  }
  if (chroma != null && chroma.spill > 0 && chroma.resolvedSpillType != null) {
    warnings.add(
      '${chroma.resolvedSpillType!.name} despill '
      '(expand=${chroma.spillExpand}) previews with the exact '
      'FFmpeg despill point model (measured); edge alpha is the '
      'fitted chromakey model',
    );
  }
  final postActive = postStages.isNotEmpty ||
      effects.rangeBlurSigma > 0 ||
      rangeDenoiseStrength > 0 ||
      postVignetteAngle != 0 ||
      postSharpnessAmount != 0 ||
      postGrainAmplitude > 0;
  if (postActive && !wholeFramePost) {
    warnings.add(
      'range/adjustment post effects preview over the base '
      'frame only on this backend; export applies them over '
      'the whole frame including overlay/text layers',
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
  final wholeFrameLut = postLut ??
      (postStages.isEmpty
          ? null
          : _bakeCache.putIfAbsent(
              'wholeframe:${postStages.map((stage) => '${stage.params.brightness},${stage.params.contrast},${stage.params.saturation},${stage.params.hueDegrees},${stage.params.hueSaturation}').join('|')}',
              () => bakeGradeLut((r, g, b) {
                var rgb = [r, g, b];
                for (final stage in postStages) {
                  rgb = applyColourStageRgb(
                    rgb[0],
                    rgb[1],
                    rgb[2],
                    stage.params,
                  );
                }
                return rgb;
              }),
            ));
  final argb = graph.canvas.backgroundColorArgb;
  final frameArgb = canvas.frameColorArgb;
  final grainSeed = (timeSeconds * 24).floorToDouble();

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
    maskAlphaBaked: maskAlphaBaked,
    chromaKey: effects.chromaKey,
    blurSigma: blurSigma,
    rangeBlurSigma: effects.rangeBlurSigma,
    vignetteAngle: vignetteAngle,
    sharpnessAmount: sharpnessAmount,
    canvasWidth: graph.canvas.width,
    canvasHeight: graph.canvas.height,
    preLut: preLut,
    postLut: postLut,
    preGrainAmplitude: preGrainAmplitude,
    postGrainAmplitude: postGrainAmplitude,
    grainSeed: grainSeed,
    postVignetteAngle: postVignetteAngle,
    postSharpnessAmount: postSharpnessAmount,
    denoiseStrength: denoiseStrength,
    rangeDenoiseStrength: rangeDenoiseStrength,
    canvasBackgroundKind: canvas.backgroundKind,
    canvasBlurSigma: canvas.backgroundBlurSigma,
    canvasDim: canvas.backgroundDim,
    backgroundImageWidth: backgroundImageWidth,
    backgroundImageHeight: backgroundImageHeight,
    wholeFramePost: wholeFramePost,
    wholeFrame: postActive
        ? WholeFramePreviewProgram(
            // The pass is self-contained: its LUT bakes the
            // whole post group even when the base shader could
            // carry the basic stages as uniforms.
            postLut: wholeFrameLut,
            rangeBlurSigma: effects.rangeBlurSigma,
            rangeDenoiseStrength: rangeDenoiseStrength,
            postGrainAmplitude: postGrainAmplitude,
            grainSeed: grainSeed,
            postVignetteAngle: postVignetteAngle,
            postSharpnessAmount: postSharpnessAmount,
            canvasWidth: graph.canvas.width,
            canvasHeight: graph.canvas.height,
          )
        : null,
    // Polygon/brush masks are shader-carried since slice F
    // (baked alpha), so no unsupported reason is CPU-honourable
    // today; the flag stays for the fallback decision shape.
    cpuCanHonour: false,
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
        'CPU preview applies the full graph (mask alpha / grade) '
        'to the still frame; export applies the same graph via '
        'FFmpeg filters (close, not pixel-identical; device GPU '
        'parity NOT RUN)',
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

/// Lattice size of a [BakedGradeLut] (49^3 entries, slice F).
const int bakedGradeLutSize = 49;

/// A composed point-operation grade baked into a colour lattice
/// texture for the shader: [size]^3 entries packed as a
/// `(size*size) x size` RGBA strip (x = blueSlice*size + red,
/// y = green), sampled trilinearly in the shader (hardware
/// bilinear in red/green, manual mix across blue slices).
///
/// Why bake: HSL bands, tone curves, colour wheels and a
/// `.cube` LUT are all point operations, but they do not fit
/// fixed shader uniforms (a 49^3 LUT alone is 117,649 entries).
/// Composing them in Dart in export order and baking the result
/// keeps one point-math implementation (the CPU reference) and
/// makes the grade live in the shader; the only added error is
/// lattice interpolation + 8-bit entry quantisation, measured
/// against the exact point math in docs/PREVIEW_PARITY.md.
class BakedGradeLut {
  BakedGradeLut(this.size, this.rgba, this.hash);

  final int size;

  /// Strip pixels, row-major RGBA, width size*size, height size.
  final Uint8List rgba;

  /// Content hash (cache key for the decoded texture).
  final String hash;

  int get stripWidth => size * size;
  int get stripHeight => size;

  /// Trilinear sample in Dart, identical interpolation to the
  /// shader (for tests and the CPU whole-frame model).
  List<double> sample(double r, double g, double b) {
    double clamp01(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);
    final sr = clamp01(r) * (size - 1);
    final sg = clamp01(g) * (size - 1);
    final sb = clamp01(b) * (size - 1);
    final r0 = sr.floor().clamp(0, size - 2);
    final g0 = sg.floor().clamp(0, size - 2);
    final b0 = sb.floor().clamp(0, size - 2);
    final fr = sr - r0;
    final fg = sg - g0;
    final fb = sb - b0;
    List<double> entry(int rr, int gg, int bb) {
      final i = (gg * stripWidth + bb * size + rr) * 4;
      return [rgba[i] / 255, rgba[i + 1] / 255, rgba[i + 2] / 255];
    }

    final out = [0.0, 0.0, 0.0];
    for (var db = 0; db <= 1; db++) {
      for (var dg = 0; dg <= 1; dg++) {
        for (var dr = 0; dr <= 1; dr++) {
          final w = (dr == 0 ? 1 - fr : fr) *
              (dg == 0 ? 1 - fg : fg) *
              (db == 0 ? 1 - fb : fb);
          final e = entry(r0 + dr, g0 + dg, b0 + db);
          for (var c = 0; c < 3; c++) {
            out[c] += w * e[c];
          }
        }
      }
    }
    return out;
  }
}

/// Baked polygon/brush mask alpha (slice F): RGBA bytes
/// (white, alpha = mask alpha) at canvas aspect, long edge
/// capped at 512, sampled by the shader as mask type 4.
/// Bilinear sampling of the baked alpha vs the exact
/// [colour.Mask.evaluateAlpha] / export geq alpha is measured
/// in the parity tool (maskPolygon/maskBrush cases).
class BakedMaskAlpha {
  const BakedMaskAlpha(this.width, this.height, this.rgba, this.hash);

  final int width;
  final int height;
  final Uint8List rgba;
  final String hash;

  /// Bilinear alpha sample at canvas uv (CPU mirror of the
  /// shader texture sample).
  double sampleAlpha(double u, double v) {
    final x = (u.clamp(0.0, 1.0) * width - 0.5).clamp(0.0, width - 1.0);
    final y = (v.clamp(0.0, 1.0) * height - 0.5).clamp(0.0, height - 1.0);
    final x0 = x.floor();
    final y0 = y.floor();
    final x1 = math.min(x0 + 1, width - 1);
    final y1 = math.min(y0 + 1, height - 1);
    final fx = x - x0;
    final fy = y - y0;
    double at(int px, int py) => rgba[(py * width + px) * 4 + 3] / 255;
    return (at(x0, y0) * (1 - fx) + at(x1, y0) * fx) * (1 - fy) +
        (at(x0, y1) * (1 - fx) + at(x1, y1) * fx) * fy;
  }
}

final _maskAlphaCache = <String, BakedMaskAlpha>{};

/// Bakes [mask] alpha at canvas aspect (long edge <= 512),
/// cached by mask identity + size (bounded, 4 entries) so
/// slider/playhead rebuilds do not re-bake.
BakedMaskAlpha bakeMaskAlpha(
  colour.Mask mask, {
  required int canvasWidth,
  required int canvasHeight,
}) {
  final aspect = canvasHeight > 0 ? canvasWidth / canvasHeight : 16 / 9;
  final width = aspect >= 1 ? 512 : math.max(16, (512 * aspect).round());
  final height = aspect >= 1 ? math.max(16, (512 / aspect).round()) : 512;
  final key = '${identityHashCode(mask)}|${mask.hashCode}|${width}x$height';
  final cached = _maskAlphaCache[key];
  if (cached != null) return cached;
  final rgba = Uint8List(width * height * 4);
  var hash = 0x811c9dc5;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final alpha = mask.evaluateAlpha((x + 0.5) / width, (y + 0.5) / height);
      final i = (y * width + x) * 4;
      final a = (alpha.clamp(0.0, 1.0) * 255).round();
      rgba[i] = 255;
      rgba[i + 1] = 255;
      rgba[i + 2] = 255;
      rgba[i + 3] = a;
      hash = ((hash ^ a) * 0x01000193) & 0xFFFFFFFF;
    }
  }
  final baked = BakedMaskAlpha(
    width,
    height,
    rgba,
    hash.toRadixString(16).padLeft(8, '0'),
  );
  _maskAlphaCache[key] = baked;
  while (_maskAlphaCache.length > 4) {
    _maskAlphaCache.remove(_maskAlphaCache.keys.first);
  }
  return baked;
}

/// Bakes [pointOp] (RGB 0..1 -> RGB 0..1) into a
/// [BakedGradeLut] lattice.
BakedGradeLut bakeGradeLut(
  List<double> Function(double r, double g, double b) pointOp, {
  int size = bakedGradeLutSize,
}) {
  final rgba = Uint8List(size * size * size * 4);
  var hash = 0x811c9dc5;
  for (var b = 0; b < size; b++) {
    for (var g = 0; g < size; g++) {
      for (var r = 0; r < size; r++) {
        final out = pointOp(r / (size - 1), g / (size - 1), b / (size - 1));
        final i = (g * size * size + b * size + r) * 4;
        for (var c = 0; c < 3; c++) {
          final v = (out[c].clamp(0.0, 1.0) * 255).round();
          rgba[i + c] = v;
          hash = ((hash ^ v) * 0x01000193) & 0xFFFFFFFF;
        }
        rgba[i + 3] = 255;
      }
    }
  }
  return BakedGradeLut(size, rgba, hash.toRadixString(16).padLeft(8, '0'));
}

/// Identity baked LUT (dummy sampler content when no grade is
/// baked; the shader only samples it when the group is baked).
BakedGradeLut get identityGradeLut => bakeGradeLut((r, g, b) => [r, g, b]);

/// Uniform-noise amplitude (0..1) for a grain slider value:
/// export `noise=alls=round(grain*0.6):allf=t+u` re-measured
/// slice A on a flat frame through the export chain: alls=30
/// gives per-channel std 17.1/12.7/20.3 (YUV-plane noise
/// converted to RGB), aggregate std ~17/255, i.e. uniform
/// amplitude alls/255 — the earlier alls/2 model understated
/// export grain by 2x (parity tool grain50Stats budgets the
/// aggregate std/mean delta).
double grainAmplitudeFor(double grain) =>
    grain <= 0 ? 0 : (grain * 0.6).round() / 255;

/// Deterministic per-channel uniform hash noise in -1..1
/// (CPU reference). Shader grain is a sin hash of the same
/// distribution/amplitude — impellerc's SkSL backend rejects
/// the integer hash (slice A, measured crash/invalid SkSL),
/// so CPU/shader/export patterns are different samples;
/// amplitude and aggregate std are budgeted in the parity
/// tool (grain50Stats).
/// RGB grain delta at pixel ([x], [y]) for [amplitude]
/// (alls/255): YUV-plane uniform noise (Y per pixel, U/V per
/// 2x2 block, plane amplitude alls/510) converted with
/// limited-range BT.601 coefficients — identical model to the
/// shader `grainNoise` (different hash sample). Slice F:
/// predicts per-channel std 17.1/12.7/20.2 at alls=30, the
/// measured export values; the old independent per-channel
/// model gave 17.3 on every channel.
List<double> grainRgbDelta(int x, int y, double seed, double amplitude) {
  final yn = grainHashNoise(x, y, 10, seed);
  final un = grainHashNoise(x ~/ 2, y ~/ 2, 11, seed);
  final vn = grainHashNoise(x ~/ 2, y ~/ 2, 12, seed);
  final a = amplitude / 2;
  return [
    a * (1.164 * yn + 1.596 * vn),
    a * (1.164 * yn - 0.392 * un - 0.813 * vn),
    a * (1.164 * yn + 2.017 * un),
  ];
}

double grainHashNoise(int x, int y, int channel, double seed) {
  var hash = (x * 374761393 +
          y * 668265263 +
          channel * 2246822519 +
          seed.toInt() * 3266489917) &
      0xFFFFFFFF;
  hash = ((hash ^ (hash >> 13)) * 1274126177) & 0xFFFFFFFF;
  return ((hash ^ (hash >> 16)) & 0xFFFF) / 0xFFFF * 2 - 1;
}

/// Bilateral denoise model parameters for an `nlmeans`
/// [strength]: blend factor and range sigma (0..1), radius-6
/// (13x13) taps at spatial sigma 4 texels in shader + CPU.
/// Slice F refit by grid search against FFmpeg `nlmeans`
/// (format=yuv420p chain) on two synthetic noisy frames
/// (parity 320x240 uniform +-20; second 160x120 Gaussian
/// sigma 18): radius 6 / spatial sigma 4 / range sigma
/// 0.02*s+0.01 beats the slice-A radius-4 model on both
/// frames (parity s6/s10/s20 2.10/2.24/2.99 -> 1.97/2.11/2.43;
/// second frame 3.17/3.28/4.42 -> 3.04/3.06/3.51). YUV
/// per-plane bilateral and patch-NLM variants were measured
/// and were not better overall. Still a labelled
/// approximation, not nlmeans (recorded in
/// docs/PREVIEW_PARITY.md).
({double blend, double rangeSigma}) denoiseModelFor(double strength) {
  if (strength <= 0) return (blend: 0, rangeSigma: 0.1);
  final blend = (strength / 6).clamp(0.25, 1.0).toDouble();
  final rangeSigma = (0.02 * strength + 0.01).clamp(0.03, 0.45).toDouble();
  return (blend: blend, rangeSigma: rangeSigma);
}

/// Exact FFmpeg `despill` point model (slice A). Despill only
/// ever lowers the green channel, for both screen types:
///
/// - green: `g' = min(g, mix*r + (1-mix)*(1-expand)*b)`
/// - blue: `g' = clamp(min(g, mix*r +
///   ((2-mix) - expand*(1-mix))*g - b), 0, 1)`
///
/// Reverse-measured against FFmpeg 9.1 on a 400-colour random
/// grid (green/blue x mix/expand in {0,0.2,0.5,0.9,1}x
/// {0,0.1,0.3,0.5,0.7,1}): mean abs diff <= 0.14/255, max
/// 1/255. Identical math in the shader (`despill`); the parity
/// tool re-measures it through the export chromakey+despill
/// chain (YUV420 conversion included) on synthetic screens.
List<double> despillRgb(
  double r,
  double g,
  double b, {
  required double mix,
  required double expand,
  required bool blueScreen,
}) {
  final limit = blueScreen
      ? mix * r + ((2 - mix) - expand * (1 - mix)) * g - b
      : mix * r + (1 - mix) * (1 - expand) * b;
  return [r, math.min(g, limit).clamp(0.0, 1.0).toDouble(), b];
}

/// Green-screen despill at expand 0 (kept for existing callers;
/// identical to [despillRgb] with `blueScreen: false, expand: 0`).
List<double> despillGreenRgb(double r, double g, double b, double mix) =>
    despillRgb(r, g, b, mix: mix, expand: 0, blueScreen: false);

/// Whole-frame post pass program: range/adjustment effects
/// over the composited stage (base + transition + overlay/text)
/// via [wholeFrameShaderSource] + `ui.ImageFilter.shader`,
/// matching export's whole-frame filters. Sigmas are in
/// export-canvas pixels; [uniformFloatsForSize] scales them to
/// stage pixels.
class WholeFramePreviewProgram {
  const WholeFramePreviewProgram({
    required this.postLut,
    required this.rangeBlurSigma,
    required this.rangeDenoiseStrength,
    required this.postGrainAmplitude,
    required this.grainSeed,
    required this.postVignetteAngle,
    required this.postSharpnessAmount,
    required this.canvasWidth,
    required this.canvasHeight,
  });

  /// Baked post point-operation group (range preset +
  /// adjustment layers), or null when the post group is
  /// spatial-only.
  final BakedGradeLut? postLut;
  final double rangeBlurSigma;
  final double rangeDenoiseStrength;
  final double postGrainAmplitude;
  final double grainSeed;
  final double postVignetteAngle;
  final double postSharpnessAmount;
  final int canvasWidth;
  final int canvasHeight;

  bool get isActive =>
      postLut != null ||
      rangeBlurSigma > 0 ||
      rangeDenoiseStrength > 0 ||
      postGrainAmplitude > 0 ||
      postVignetteAngle != 0 ||
      postSharpnessAmount != 0;

  /// Uniform floats in whole-frame shader declaration order:
  /// uSize(2) uControl(4) uPost(4) uDenoise(4) = 14. The
  /// engine overwrites uSize with the input size; the values
  /// here are the stage size for CPU/tests.
  List<double> uniformFloatsForSize({
    required double targetWidth,
    required double targetHeight,
  }) {
    final scale = canvasWidth > 0 ? targetWidth / canvasWidth : 1.0;
    final denoise = denoiseModelFor(rangeDenoiseStrength);
    return [
      targetWidth,
      targetHeight,
      rangeBlurSigma * scale,
      postGrainAmplitude,
      grainSeed + 31.7,
      postLut != null ? 1.0 : 0.0,
      postVignetteAngle,
      postSharpnessAmount,
      scale,
      bakedGradeLutSize.toDouble(),
      denoise.blend,
      denoise.rangeSigma,
      denoise.blend > 0 ? 1.0 : 0.0,
      0.0,
    ];
  }
}

/// Total float uniforms the whole-frame shader declares.
const int wholeFrameUniformFloatCount = 14;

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
/// FFmpeg `colorbalance` band weights by HSL lightness,
/// measured on a grey ramp (offset 0.5, pl=0; slice F
/// re-measured with negative offsets too): shadows act below
/// lightness ~0.25, midtones peak at ~0.25, highlights ramp
/// in by ~0.41 and then plateau at full weight to white —
/// the apparent fall-off past 0.63 in the earlier table was
/// 8-bit clipping of the positive probe offset, not a weight
/// fall-off (a -0.5 highlight offset shifts a 0.73-lightness
/// pixel by the full 0.349). Table over lightness 0..1 in
/// 1/16 steps, linearly interpolated; max shift is 0.698x
/// the offset (measured).
const List<double> _cbShadowWeights = [
  1,
  1,
  0.831,
  0.325,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
];
const List<double> _cbMidWeights = [
  0,
  0,
  0.169,
  0.675,
  1,
  0.663,
  0.158,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
];
const List<double> _cbHighlightWeights = [
  0,
  0,
  0,
  0,
  0,
  0.348,
  0.842,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
];

double _cbWeight(List<double> table, double lightness) {
  final pos = lightness.clamp(0.0, 1.0) * 16;
  final i = pos.floor().clamp(0, 15);
  final f = pos - i;
  return table[i] * (1 - f) + table[i + 1] * f;
}

/// One FFmpeg `colorbalance` application: per-band RGB offsets
/// (-1..1) weighted by lightness; preserve-lightness shifts all
/// channels so HSL lightness is restored (measured).
List<double> applyColorBalanceRgb(
  double r,
  double g,
  double b, {
  required List<double> shadows,
  required List<double> midtones,
  required List<double> highlights,
  required bool preserveLightness,
}) {
  double clamp01(double x) => x < 0 ? 0 : (x > 1 ? 1 : x);
  final lightness =
      (math.max(r, math.max(g, b)) + math.min(r, math.min(g, b))) / 2;
  final ws = _cbWeight(_cbShadowWeights, lightness);
  final wm = _cbWeight(_cbMidWeights, lightness);
  final wh = _cbWeight(_cbHighlightWeights, lightness);
  final src = [r, g, b];
  var out = [
    for (var c = 0; c < 3; c++)
      src[c] +
          0.698 * (shadows[c] * ws + midtones[c] * wm + highlights[c] * wh),
  ];
  if (preserveLightness) {
    // Measured FFmpeg 9.1 behaviour (slice F): with pl=1, if
    // any channel leaves 0..1 after the offsets, the result
    // collapses to grey at the original lightness (e.g.
    // (124,249,150) with a +0.04 green-highlight offset, and
    // (200,100,50) with rh=0.5, both export as flat grey;
    // just inside range the additive restore below applies).
    // Modelling the branch keeps preview = export at extreme
    // wheels/tint instead of showing colour export greys out.
    if (out.any((c) => c < 0 || c > 1)) {
      final grey = clamp01(lightness);
      return [grey, grey, grey];
    }
    final newLightness = (math.max(out[0], math.max(out[1], out[2])) +
            math.min(out[0], math.min(out[1], out[2]))) /
        2;
    final delta = lightness - newLightness;
    out = [for (final c in out) c + delta];
  }
  return [for (final c in out) clamp01(c)];
}

List<double> applyColourWheelsRgb(
  double r,
  double g,
  double b,
  colour.ColourWheels wheels,
) {
  if (wheels.isIdentity) return [r, g, b];
  final lift = wheels.lift.rgbOffsets;
  final gamma = wheels.gamma.rgbOffsets;
  final gain = wheels.gain.rgbOffsets;
  return applyColorBalanceRgb(
    r,
    g,
    b,
    shadows: [lift.r, lift.g, lift.b],
    midtones: [gamma.r, gamma.g, gamma.b],
    highlights: [gain.r, gain.g, gain.b],
    preserveLightness: wheels.preserveLightness,
  );
}

/// FFmpeg `colortemperature` gains for [kelvin]: Planckian
/// approximation (Helland), normalised to max 1. Measured
/// against FFmpeg on a colour grid (2026-12-29): gains match
/// to <0.004 at 3000/4750/5625/6500/7375/10000 K.
List<double> colorTemperatureGains(double kelvin) {
  final t = kelvin.clamp(1000.0, 40000.0) / 100;
  final r = t <= 66
      ? 255.0
      : 329.698727446 * math.pow(t - 60, -0.1332047592).toDouble();
  final g = t <= 66
      ? 99.4708025861 * math.log(t) - 161.1195681661
      : 288.1221695283 * math.pow(t - 60, -0.0755148492).toDouble();
  final b = t >= 66
      ? 255.0
      : (t <= 19 ? 0.0 : 138.5177312231 * math.log(t - 10) - 305.0447927307);
  final m = math.max(r, math.max(g, b));
  return [
    (r / m).clamp(0.0, 1.0),
    (g / m).clamp(0.0, 1.0),
    (b / m).clamp(0.0, 1.0),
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

  /// Point operations only: skip the spatial vignette/grain
  /// (the shader carries those as uniforms; the baked grade
  /// LUT is built from this form).
  bool pointOnly = false,
}) {
  double clamp01(double x) => x < 0 ? 0 : (x > 1 ? 1 : x);
  final adj = grade.adjustment;
  var rgb = [r, g, b];

  // Exposure first, matching the adjustment chain order.
  // No clamp here (or after temperature below): the FFmpeg
  // chain carries >1 headroom between filters (16-bit
  // formats), so exposure-then-temperature keeps a clipped
  // channel bright where clamping each stage darkened it —
  // that was most of the combined-grade ~25/255 diff
  // (slice F breakdown). Curves/HSL/LUT clamp their input,
  // as their FFmpeg filters do; the final result clamps.
  if (adj.exposure != 0) {
    final gain = math.pow(2, adj.exposure / 50).toDouble();
    rgb = [for (final c in rgb) c * gain];
  }
  // Brightness/contrast/saturation: identical stage math to the
  // shader and the colorbalance/curves/hue export chain.
  rgb = applyColourStageRgb(rgb[0], rgb[1], rgb[2], grade.basicParams);
  // Temperature: exact colortemperature gains at the export
  // kelvin (6500 - slider*35). Tint: the export colorbalance
  // midtones offsets, same fitted model as the wheels.
  if (adj.temperature != 0) {
    final gains = colorTemperatureGains(6500 - adj.temperature * 35);
    rgb = [for (var c = 0; c < 3; c++) rgb[c] * gains[c]];
  }
  if (adj.tint != 0) {
    final t = adj.tint / 100;
    rgb = applyColorBalanceRgb(
      rgb[0],
      rgb[1],
      rgb[2],
      shadows: const [0, 0, 0],
      midtones: [0.25 * t, -0.5 * t, 0.25 * t],
      highlights: const [0, 0, 0],
      preserveLightness: true,
    );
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
  if (!pointOnly && adj.vignette != 0) {
    final angle = adj.vignette.sign * adj.vignette.abs() / 100 * math.pi / 2;
    final factor = vignetteFactorAt(u, v, frameWidth, frameHeight, angle);
    rgb = applyVignetteRgb(rgb[0], rgb[1], rgb[2], factor);
  }
  // Grain: per-channel uniform hash noise at the measured
  // FFmpeg noise amplitude (see grainAmplitudeFor; export
  // noise is temporal, so the pattern is a different sample
  // of the same distribution, never pattern-identical).
  if (!pointOnly && adj.grain != 0) {
    final amp = grainAmplitudeFor(adj.grain);
    final delta = grainRgbDelta(pixelX, pixelY, 0, amp);
    rgb = [for (var c = 0; c < 3; c++) clamp01(rgb[c] + delta[c])];
  }
  // HSL per-hue: exact FFmpeg huesaturation point model (slice
  // A; sequential per-band filters, measured max 1/255 vs
  // FFmpeg in RGB). This is the math baked into the grade LUT,
  // so shader preview and export HSL agree up to lattice
  // interpolation + the export YUV420 conversion.
  if (!grade.hsl.isIdentity) {
    rgb = grade.hsl.applyFfmpegModel(
      clamp01(rgb[0]),
      clamp01(rgb[1]),
      clamp01(rgb[2]),
    );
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
  return [for (final c in rgb) clamp01(c)];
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

  /// Parsed LUTs by path (clip + adjustment grades); takes
  /// precedence over the single [lut] when supplied.
  Map<String, colour.CubeLut> lutsByPath = const {},

  /// Canvas background image pixels when the canvas background
  /// is an image (cover-sampled, dimmed, as in the shader).
  RgbaImage? backgroundImage,
}) {
  colour.CubeLut? lutFor(ColourGradeNode grade) =>
      grade.hasLut ? (lutsByPath[grade.lutPath] ?? lut) : null;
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
  final rangeSourcePx = program.wholeFramePost || program.canvasWidth <= 0
      ? 0.0
      : program.rangeBlurSigma * source.width / program.canvasWidth;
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
      fg = stage.grade != null
          ? applyColourGradeRgb(
              fg[0],
              fg[1],
              fg[2],
              stage.grade!,
              lut: lutFor(stage.grade!),
              pointOnly: true,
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
      var colour = canvasBackgroundAt(
        program,
        source,
        backgroundImage,
        (px + 0.5) / targetWidth,
        (py + 0.5) / targetHeight,
        targetWidth,
        targetHeight,
      );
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
        final denoiseStrength = program.denoiseStrength > 0
            ? program.denoiseStrength
            : (program.wholeFramePost ? 0.0 : program.rangeDenoiseStrength);
        if (denoiseStrength > 0 && combinedBlurPx <= 0.01) {
          fg = bilateralStaged(
            program,
            stagedAt,
            sampleU,
            sampleV,
            frameU,
            frameV,
            px,
            py,
            centre,
            denoiseStrength,
            source,
          );
        }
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
        if (program.preGrainAmplitude > 0) {
          final delta = grainRgbDelta(
              px, py, program.grainSeed, program.preGrainAmplitude);
          fg = [
            for (var c = 0; c < 3; c++) (fg[c] + delta[c]).clamp(0.0, 1.0),
          ];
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
          final key = program.chromaKey!;
          if (key.spill > 0 && key.resolvedSpillType != null) {
            fg = despillRgb(
              fg[0],
              fg[1],
              fg[2],
              mix: key.spill,
              expand: key.spillExpand,
              blueScreen: key.resolvedSpillType?.name == 'blue',
            );
          }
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
        if (program.wholeFramePost) continue;
        final graded = stage.grade != null
            ? applyColourGradeRgb(
                colour[0],
                colour[1],
                colour[2],
                stage.grade!,
                lut: lutFor(stage.grade!),
                pointOnly: true,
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
      if (!program.wholeFramePost && program.postVignetteAngle != 0) {
        final factor = vignetteFactorAt(
          (px + 0.5) / targetWidth,
          (py + 0.5) / targetHeight,
          targetWidth.toDouble(),
          targetHeight.toDouble(),
          program.postVignetteAngle,
        );
        colour = applyVignetteRgb(colour[0], colour[1], colour[2], factor);
      }
      if (!program.wholeFramePost && program.postGrainAmplitude > 0) {
        final delta = grainRgbDelta(
          px,
          py,
          program.grainSeed + 31.7,
          program.postGrainAmplitude,
        );
        colour = [
          for (var c = 0; c < 3; c++) (colour[c] + delta[c]).clamp(0.0, 1.0),
        ];
      }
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

/// Canvas background colour at canvas uv ([u], [v]), identical
/// math to the shader `canvasBackground`: colour, blurred
/// cover fill from the source frame, or cover image, dimmed.
/// [targetWidth]/[targetHeight] scale the blur sigma from
/// export-canvas pixels.
List<double> canvasBackgroundAt(
  GpuPreviewProgram program,
  RgbaImage source,
  RgbaImage? backgroundImage,
  double u,
  double v,
  int targetWidth,
  int targetHeight,
) {
  switch (program.canvasBackgroundKind) {
    case CanvasBackgroundKind.colour:
      return List<double>.of(program.backgroundRgb);
    case CanvasBackgroundKind.blur:
      final canvasAspect = targetWidth / targetHeight;
      final visibleW = program.frameAspect > canvasAspect
          ? canvasAspect / program.frameAspect
          : 1.0;
      final visibleH = program.frameAspect > canvasAspect
          ? 1.0
          : program.frameAspect / canvasAspect;
      final scaleU = program.cropWidth * visibleW;
      final scaleV = program.cropHeight * visibleH;
      final offsetU = program.cropLeft + (program.cropWidth - scaleU) / 2;
      final offsetV = program.cropTop + (program.cropHeight - scaleV) / 2;
      final bgU = offsetU + u * scaleU;
      final bgV = offsetV + v * scaleV;
      final sigma = program.canvasWidth > 0
          ? program.canvasBlurSigma * targetWidth / program.canvasWidth
          : program.canvasBlurSigma;
      List<double> sample(double su, double sv) {
        final x = (su.clamp(0.0, 1.0) * source.width - 0.5)
            .clamp(0.0, source.width - 1.0);
        final y = (sv.clamp(0.0, 1.0) * source.height - 0.5)
            .clamp(0.0, source.height - 1.0);
        final x0 = x.floor();
        final y0 = y.floor();
        final x1 = math.min(x0 + 1, source.width - 1);
        final y1 = math.min(y0 + 1, source.height - 1);
        final fx = x - x0;
        final fy = y - y0;
        List<double> texel(int px, int py) {
          final i = (py * source.width + px) * 4;
          return [
            source.pixels[i] / 255,
            source.pixels[i + 1] / 255,
            source.pixels[i + 2] / 255,
          ];
        }

        final tl = texel(x0, y0);
        final tr = texel(x1, y0);
        final bl = texel(x0, y1);
        final br = texel(x1, y1);
        return [
          for (var c = 0; c < 3; c++)
            (tl[c] * (1 - fx) + tr[c] * fx) * (1 - fy) +
                (bl[c] * (1 - fx) + br[c] * fx) * fy,
        ];
      }

      List<double> bg;
      if (sigma <= 0.01) {
        bg = sample(bgU, bgV);
      } else {
        final stepU = sigma * 0.5 / targetWidth * scaleU;
        final stepV = sigma * 0.5 / targetHeight * scaleV;
        final sum = [0.0, 0.0, 0.0];
        var weightSum = 0.0;
        for (var j = -6; j <= 6; j++) {
          for (var i = -6; i <= 6; i++) {
            final w = math.exp(-(i * i + j * j) / 8);
            final tap = sample(bgU + i * stepU, bgV + j * stepV);
            for (var c = 0; c < 3; c++) {
              sum[c] += w * tap[c];
            }
            weightSum += w;
          }
        }
        bg = [for (var c = 0; c < 3; c++) sum[c] / weightSum];
      }
      return [for (var c = 0; c < 3; c++) bg[c] * (1 - program.canvasDim)];
    case CanvasBackgroundKind.image:
      final image = backgroundImage;
      if (image == null) {
        throw StateError(
          'canvas image background pixels were not supplied to '
          'the CPU reference; refusing to preview without it',
        );
      }
      final canvasAspect = targetWidth / targetHeight;
      final imageAspect = image.width / image.height;
      final scaleU =
          imageAspect > canvasAspect ? canvasAspect / imageAspect : 1.0;
      final scaleV =
          imageAspect > canvasAspect ? 1.0 : imageAspect / canvasAspect;
      final su = (1 - scaleU) / 2 + u * scaleU;
      final sv = (1 - scaleV) / 2 + v * scaleV;
      final x = (su.clamp(0.0, 1.0) * image.width).floor().clamp(
            0,
            image.width - 1,
          );
      final y = (sv.clamp(0.0, 1.0) * image.height).floor().clamp(
            0,
            image.height - 1,
          );
      final i = (y * image.width + x) * 4;
      return [
        for (var c = 0; c < 3; c++)
          image.pixels[i + c] / 255 * (1 - program.canvasDim),
      ];
  }
}

/// Bilateral denoise over staged neighbours, identical math to
/// the shader `bilateralStaged` (see [denoiseModelFor]).
List<double> bilateralStaged(
  GpuPreviewProgram program,
  List<double> Function(
    double sampleU,
    double sampleV,
    double frameU,
    double frameV,
    int px,
    int py,
  ) stagedAt,
  double sampleU,
  double sampleV,
  double frameU,
  double frameV,
  int px,
  int py,
  List<double> centre,
  double strength,
  RgbaImage source,
) {
  final model = denoiseModelFor(strength);
  if (model.blend <= 0) return centre;
  final stepU = 1.0 / source.width;
  final stepV = 1.0 / source.height;
  final sum = [0.0, 0.0, 0.0];
  var weightSum = 0.0;
  for (var j = -6; j <= 6; j++) {
    for (var i = -6; i <= 6; i++) {
      final tap = stagedAt(
        sampleU + i * stepU,
        sampleV + j * stepV,
        frameU,
        frameV,
        px,
        py,
      );
      var distSq = 0.0;
      for (var c = 0; c < 3; c++) {
        final d = tap[c] - centre[c];
        distSq += d * d;
      }
      final w = math.exp(-(i * i + j * j) / 32.0) *
          math.exp(-distSq / (6 * model.rangeSigma * model.rangeSigma));
      for (var c = 0; c < 3; c++) {
        sum[c] += w * tap[c];
      }
      weightSum += w;
    }
  }
  return [
    for (var c = 0; c < 3; c++)
      centre[c] + (sum[c] / weightSum - centre[c]) * model.blend,
  ];
}

/// CPU model of the whole-frame post pass over a composited
/// stage frame (base + transition + overlay/text), identical
/// math to [wholeFrameShaderSource]: range denoise (bilateral
/// model), range blur (13x13 Gaussian), post sharpen (luma
/// unsharp), baked post grade LUT, post vignette, post grain.
/// This is the measured-parity reference for whole-frame
/// range/adjustment preview; the frame is treated as already
/// at stage size, sigmas scale from export-canvas pixels.
RgbaImage renderWholeFrameCpuReference(
  WholeFramePreviewProgram program,
  RgbaImage frame,
) {
  final width = frame.width;
  final height = frame.height;
  final scale = program.canvasWidth > 0 ? width / program.canvasWidth : 1.0;
  List<double> texelAt(int x, int y) {
    final cx = x.clamp(0, width - 1);
    final cy = y.clamp(0, height - 1);
    final i = (cy * width + cx) * 4;
    return [
      frame.pixels[i] / 255,
      frame.pixels[i + 1] / 255,
      frame.pixels[i + 2] / 255,
    ];
  }

  List<double> gaussianAt(int x, int y, double sigma) {
    if (sigma <= 0.01) return texelAt(x, y);
    final step = sigma * 0.5;
    final sum = [0.0, 0.0, 0.0];
    var weightSum = 0.0;
    for (var j = -6; j <= 6; j++) {
      for (var i = -6; i <= 6; i++) {
        final w = math.exp(-(i * i + j * j) / 8);
        final tap = texelAt(
          (x + i * step).round(),
          (y + j * step).round(),
        );
        for (var c = 0; c < 3; c++) {
          sum[c] += w * tap[c];
        }
        weightSum += w;
      }
    }
    return [for (var c = 0; c < 3; c++) sum[c] / weightSum];
  }

  final out = Uint8List(width * height * 4);
  final denoise = denoiseModelFor(program.rangeDenoiseStrength);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      var colour = texelAt(x, y);
      if (denoise.blend > 0) {
        final centre = colour;
        final sum = [0.0, 0.0, 0.0];
        var weightSum = 0.0;
        for (var j = -6; j <= 6; j++) {
          for (var i = -6; i <= 6; i++) {
            final tap = texelAt(x + i, y + j);
            var distSq = 0.0;
            for (var c = 0; c < 3; c++) {
              final d = tap[c] - centre[c];
              distSq += d * d;
            }
            final w = math.exp(-(i * i + j * j) / 32.0) *
                math.exp(
                  -distSq / (6 * denoise.rangeSigma * denoise.rangeSigma),
                );
            for (var c = 0; c < 3; c++) {
              sum[c] += w * tap[c];
            }
            weightSum += w;
          }
        }
        colour = [
          for (var c = 0; c < 3; c++)
            centre[c] + (sum[c] / weightSum - centre[c]) * denoise.blend,
        ];
      }
      if (program.rangeBlurSigma > 0) {
        colour = gaussianAt(x, y, program.rangeBlurSigma * scale);
      }
      if (program.postSharpnessAmount != 0) {
        final blurred = gaussianAt(x, y, math.max(scale, 0.01));
        double luma(List<double> rgb) =>
            0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2];
        final delta =
            program.postSharpnessAmount * (luma(texelAt(x, y)) - luma(blurred));
        colour = [
          for (var c = 0; c < 3; c++) (colour[c] + delta).clamp(0.0, 1.0),
        ];
      }
      if (program.postLut != null) {
        colour = program.postLut!.sample(colour[0], colour[1], colour[2]);
      }
      if (program.postVignetteAngle != 0) {
        final factor = vignetteFactorAt(
          (x + 0.5) / width,
          (y + 0.5) / height,
          width.toDouble(),
          height.toDouble(),
          program.postVignetteAngle,
        );
        colour = applyVignetteRgb(colour[0], colour[1], colour[2], factor);
      }
      if (program.postGrainAmplitude > 0) {
        final delta = grainRgbDelta(
          x,
          y,
          program.grainSeed + 31.7,
          program.postGrainAmplitude,
        );
        colour = [
          for (var c = 0; c < 3; c++) (colour[c] + delta[c]).clamp(0.0, 1.0),
        ];
      }
      final i = (y * width + x) * 4;
      out[i] = (colour[0].clamp(0.0, 1.0) * 255).round();
      out[i + 1] = (colour[1].clamp(0.0, 1.0) * 255).round();
      out[i + 2] = (colour[2].clamp(0.0, 1.0) * 255).round();
      out[i + 3] = frame.pixels[i + 3];
    }
  }
  return RgbaImage(width, height, out);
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
    'uniform vec4 uChromaC;',
    'uniform vec4 uGrade;',
    'uniform vec4 uGradeB;',
    'uniform vec4 uDenoise;',
    'uniform vec4 uCanvasBg;',
    'uniform vec4 uCanvasBgB;',
    'uniform sampler2D uTex0Source;',
    'uniform sampler2D uTex1PreLut;',
    'uniform sampler2D uTex2PostLut;',
    'uniform sampler2D uTex3Background;',
    'uniform sampler2D uTex4MaskAlpha;',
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

/// Structural validation of the whole-frame shader source:
/// engine requirements for `ui.ImageFilter.shader` (first
/// uniform a vec2, at least one sampler) plus the declared
/// uniform/sampler order the Dart uniform layout assumes.
List<String> validateWholeFrameShaderSource(String source) {
  final problems = <String>[];
  const expected = [
    'uniform vec2 uSize;',
    'uniform vec4 uControl;',
    'uniform vec4 uPost;',
    'uniform vec4 uDenoise;',
    'uniform sampler2D uTex0Stage;',
    'uniform sampler2D uTex1PostLut;',
  ];
  var lastIndex = -1;
  for (final declaration in expected) {
    final first = source.indexOf(declaration);
    if (first < 0) {
      problems.add('missing declaration: $declaration');
      continue;
    }
    if (source.indexOf(declaration, first + 1) >= 0) {
      problems.add('duplicate declaration: $declaration');
    }
    if (first < lastIndex) {
      problems.add('declaration out of order: $declaration');
    }
    lastIndex = first;
  }
  if (!source.contains('#include <flutter/runtime_effect.glsl>')) {
    problems.add('missing flutter/runtime_effect.glsl include');
  }
  if (!source.contains('void main()')) {
    problems.add('missing void main()');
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
