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
/// and cross-patch NLM denoise (labelled `nlmeans` approximation,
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
uniform vec4 uLibraryControl;
uniform vec4 uLibrary0;
uniform vec4 uLibrary1;
uniform vec4 uLibrary2;
uniform vec4 uLibrary3;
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
  // Slice H two-lattice split: triple-height strip (exact
  // op, smooth extension, signed collapse margin). The
  // interpolated margin sign picks the half so bilinear
  // never mixes across the discontinuity.
  float split = uLibraryControl.z;
  float halfOffset = 0.0;
  float rows = size;
  if (split > 0.5) {
    rows = size * 3.0;
    vec2 marginUv0 = vec2((b0 * size + scaled.r + 0.5) / (size * size),
        (scaled.g + 0.5) / rows + 2.0 / 3.0);
    vec2 marginUv1 = vec2((b1 * size + scaled.r + 0.5) / (size * size),
        (scaled.g + 0.5) / rows + 2.0 / 3.0);
    float margin = mix(texture(uTex1PreLut, marginUv0).r,
        texture(uTex1PreLut, marginUv1).r, bf);
    if (margin >= 0.5) halfOffset = 1.0 / 3.0;
  }
  vec2 uv0 = vec2((b0 * size + scaled.r + 0.5) / (size * size),
      (scaled.g + 0.5) / rows + halfOffset);
  vec2 uv1 = vec2((b1 * size + scaled.r + 0.5) / (size * size),
      (scaled.g + 0.5) / rows + halfOffset);
  return mix(texture(uTex1PreLut, uv0).rgb, texture(uTex1PreLut, uv1).rgb, bf);
}

vec3 samplePostLut(vec3 rgb) {
  float size = uDenoise.z;
  vec3 scaled = clamp(rgb, 0.0, 1.0) * (size - 1.0);
  float b0 = floor(scaled.b);
  float bf = scaled.b - b0;
  float b1 = min(b0 + 1.0, size - 1.0);
  // Slice H two-lattice split: triple-height strip (exact
  // op, smooth extension, signed collapse margin). The
  // interpolated margin sign picks the half so bilinear
  // never mixes across the discontinuity.
  float split = uLibraryControl.w;
  float halfOffset = 0.0;
  float rows = size;
  if (split > 0.5) {
    rows = size * 3.0;
    vec2 marginUv0 = vec2((b0 * size + scaled.r + 0.5) / (size * size),
        (scaled.g + 0.5) / rows + 2.0 / 3.0);
    vec2 marginUv1 = vec2((b1 * size + scaled.r + 0.5) / (size * size),
        (scaled.g + 0.5) / rows + 2.0 / 3.0);
    float margin = mix(texture(uTex2PostLut, marginUv0).r,
        texture(uTex2PostLut, marginUv1).r, bf);
    if (margin >= 0.5) halfOffset = 1.0 / 3.0;
  }
  vec2 uv0 = vec2((b0 * size + scaled.r + 0.5) / (size * size),
      (scaled.g + 0.5) / rows + halfOffset);
  vec2 uv1 = vec2((b1 * size + scaled.r + 0.5) / (size * size),
      (scaled.g + 0.5) / rows + halfOffset);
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

// Cross-patch non-local-means approximation of export
// nlmeans (slice H): 13x13 candidates at one-texel steps,
// spatial sigma 6 texels, candidate weight from the mean
// squared difference over a 5-tap cross patch around the
// centre vs around the candidate, range sigma uDenoise.y,
// blended by uDenoise.x. Strength mapping and measured
// diff vs nlmeans are in docs/PREVIEW_PARITY.md; labelled
// approximation, not nlmeans.
vec3 bilateralStaged(vec2 sampleUv, float preStages, vec3 centre) {
  vec2 stepUv = 1.0 / uTextureSize;
  vec2 inset = 0.5 / uTextureSize;
  vec2 lo = uCrop.xy + inset;
  vec2 hi = uCrop.xy + uCrop.zw - inset;
  vec3 patchCentre[5];
  patchCentre[0] = centre;
  patchCentre[1] = stagedColour(
      clamp(sampleUv + vec2(stepUv.x, 0.0), lo, hi), preStages);
  patchCentre[2] = stagedColour(
      clamp(sampleUv - vec2(stepUv.x, 0.0), lo, hi), preStages);
  patchCentre[3] = stagedColour(
      clamp(sampleUv + vec2(0.0, stepUv.y), lo, hi), preStages);
  patchCentre[4] = stagedColour(
      clamp(sampleUv - vec2(0.0, stepUv.y), lo, hi), preStages);
  vec3 sum = vec3(0.0);
  float weightSum = 0.0;
  for (int j = -6; j <= 6; j++) {
    for (int i = -6; i <= 6; i++) {
      vec2 tapUv = clamp(
          sampleUv + vec2(float(i), float(j)) * stepUv, lo, hi);
      vec3 tap = stagedColour(tapUv, preStages);
      float dist = 0.0;
      vec3 d0 = tap - patchCentre[0];
      dist += dot(d0, d0);
      vec3 d1 = stagedColour(clamp(tapUv + vec2(stepUv.x, 0.0), lo, hi),
              preStages) -
          patchCentre[1];
      dist += dot(d1, d1);
      vec3 d2 = stagedColour(clamp(tapUv - vec2(stepUv.x, 0.0), lo, hi),
              preStages) -
          patchCentre[2];
      dist += dot(d2, d2);
      vec3 d3 = stagedColour(clamp(tapUv + vec2(0.0, stepUv.y), lo, hi),
              preStages) -
          patchCentre[3];
      dist += dot(d3, d3);
      vec3 d4 = stagedColour(clamp(tapUv - vec2(0.0, stepUv.y), lo, hi),
              preStages) -
          patchCentre[4];
      dist += dot(d4, d4);
      dist /= 5.0;
      float w = exp(-float(i * i + j * j) / 72.0) *
          exp(-dist / (6.0 * uDenoise.y * uDenoise.y));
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

// Slice H library-stack ops (see LibraryPreviewOp in Dart;
// identical math to applyLibraryOps). uLibraryControl.x is
// the op count; uLibrary0..3 = (kind, strength, param, 0).
vec4 libraryOpAt(float i) {
  if (i < 0.5) return uLibrary0;
  if (i < 1.5) return uLibrary1;
  if (i < 2.5) return uLibrary2;
  return uLibrary3;
}

bool libraryIsSpatial(float kind) {
  return kind == 1.0 || kind == 2.0 || kind == 3.0 || kind == 4.0 ||
      kind == 8.0 || kind == 9.0 || kind == 10.0 || kind == 11.0 ||
      kind == 12.0 || kind == 14.0 || kind == 16.0 || kind == 17.0 ||
      kind == 18.0 || kind == 20.0 || kind == 24.0 || kind == 25.0;
}

vec3 librarySaturation(vec3 rgb, float factor) {
  if (factor == 1.0) return rgb;
  float y = 16.0 / 255.0 + (219.0 / 255.0) * luma601(rgb);
  float cb = 128.0 / 255.0 + (224.0 / 255.0) *
      (-0.168736 * rgb.r - 0.331264 * rgb.g + 0.5 * rgb.b);
  float cr = 128.0 / 255.0 + (224.0 / 255.0) *
      (0.5 * rgb.r - 0.418688 * rgb.g - 0.081312 * rgb.b);
  cb = 128.0 / 255.0 + (cb - 128.0 / 255.0) * factor;
  cr = 128.0 / 255.0 + (cr - 128.0 / 255.0) * factor;
  float yy = (y - 16.0 / 255.0) * (255.0 / 219.0);
  float uu = (cb - 128.0 / 255.0) * (255.0 / 224.0);
  float vv = (cr - 128.0 / 255.0) * (255.0 / 224.0);
  return clamp(vec3(yy + 1.402 * vv,
      yy - 0.344136 * uu - 0.714136 * vv, yy + 1.772 * uu), 0.0, 1.0);
}


vec3 libraryToYuv(vec3 rgb) {
  return vec3(16.0 / 255.0 + (219.0 / 255.0) * luma601(rgb),
      128.0 / 255.0 + (224.0 / 255.0) *
          (-0.168736 * rgb.r - 0.331264 * rgb.g + 0.5 * rgb.b),
      128.0 / 255.0 + (224.0 / 255.0) *
          (0.5 * rgb.r - 0.418688 * rgb.g - 0.081312 * rgb.b));
}

vec3 libraryFromYuv(vec3 yuv) {
  float yy = (yuv.x - 16.0 / 255.0) * (255.0 / 219.0);
  float uu = (yuv.y - 128.0 / 255.0) * (255.0 / 224.0);
  float vv = (yuv.z - 128.0 / 255.0) * (255.0 / 224.0);
  return clamp(vec3(yy + 1.402 * vv,
      yy - 0.344136 * uu - 0.714136 * vv, yy + 1.772 * uu), 0.0, 1.0);
}

// FFmpeg maskedmerge with a grey mask on yuv420p (measured
// slice H): luma merges by mask (white = centre), chroma
// planes average the two inputs (the grey mask carries no
// chroma), so this is not an RGB merge.
vec3 libraryMaskedMerge(vec3 surround, vec3 centre, float mask) {
  vec3 a = libraryToYuv(surround);
  vec3 b = libraryToYuv(centre);
  return libraryFromYuv(vec3(mix(a.x, b.x, mask),
      (a.y + b.y) * 0.5, (a.z + b.z) * 0.5));
}

float libraryCurve3(float v, float y0, float y1, float y2) {
  float x = clamp(v, 0.0, 1.0);
  return x < 0.5 ? mix(y0, y1, x * 2.0) : mix(y1, y2, x * 2.0 - 1.0);
}

vec3 libraryCurve3All(vec3 rgb, float y0, float y1, float y2) {
  return vec3(libraryCurve3(rgb.r, y0, y1, y2),
      libraryCurve3(rgb.g, y0, y1, y2), libraryCurve3(rgb.b, y0, y1, y2));
}

float libraryCurve4(float v, float x1, float x2, float y1, float y2) {
  float x = clamp(v, 0.0, 1.0);
  if (x < x1) return mix(0.0, y1, x / x1);
  if (x < x2) return mix(y1, y2, (x - x1) / (x2 - x1));
  return mix(y2, 1.0, (x - x2) / (1.0 - x2));
}

vec3 libraryCurve4All(vec3 rgb, float x1, float x2, float y1, float y2) {
  return vec3(libraryCurve4(rgb.r, x1, x2, y1, y2),
      libraryCurve4(rgb.g, x1, x2, y1, y2),
      libraryCurve4(rgb.b, x1, x2, y1, y2));
}

// Measured pseudocolor=turbo ramp on yuv420p grey input
// (17 points over luma 0..1, slice H; export stream format).
vec3 libraryThermal(float t) {
  float pos = clamp(t, 0.0, 1.0) * 16.0;
  float i = min(floor(pos), 15.0);
  float f = pos - i;
  vec3 a;
  vec3 b;
  if (i < 0.5) { a = vec3(47, 38, 132); b = vec3(54, 79, 196); }
  else if (i < 1.5) { a = vec3(54, 79, 196); b = vec3(46, 118, 226); }
  else if (i < 2.5) { a = vec3(46, 118, 226); b = vec3(34, 161, 223); }
  else if (i < 3.5) { a = vec3(34, 161, 223); b = vec3(26, 200, 196); }
  else if (i < 4.5) { a = vec3(26, 200, 196); b = vec3(33, 232, 154); }
  else if (i < 5.5) { a = vec3(33, 232, 154); b = vec3(54, 253, 116); }
  else if (i < 6.5) { a = vec3(54, 253, 116); b = vec3(90, 255, 81); }
  else if (i < 7.5) { a = vec3(90, 255, 81); b = vec3(134, 255, 56); }
  else if (i < 8.5) { a = vec3(134, 255, 56); b = vec3(176, 238, 42); }
  else if (i < 9.5) { a = vec3(176, 238, 42); b = vec3(207, 212, 38); }
  else if (i < 10.5) { a = vec3(207, 212, 38); b = vec3(224, 175, 32); }
  else if (i < 11.5) { a = vec3(224, 175, 32); b = vec3(223, 132, 25); }
  else if (i < 12.5) { a = vec3(223, 132, 25); b = vec3(211, 88, 13); }
  else if (i < 13.5) { a = vec3(211, 88, 13); b = vec3(194, 49, 1); }
  else if (i < 14.5) { a = vec3(194, 49, 1); b = vec3(172, 17, 0); }
  else { a = vec3(172, 17, 0); b = vec3(150, 0, 0); }
  return mix(a, b, f) / 255.0;
}

vec3 libraryPointOp(vec3 rgb, vec4 op, vec2 frameUv, vec2 pixel) {
  float kind = op.x;
  float s = clamp(op.y, 0.0, 1.0);
  if (kind == 5.0) {
    float step = floor(64.0 * s + 8.0 + 0.5);
    return floor(clamp(rgb, 0.0, 1.0) * 255.0 / step) * step / 255.0;
  }
  if (kind == 6.0) return rgb + (1.0 - 2.0 * rgb) * s;
  if (kind == 7.0) return mix(rgb, libraryThermal(luma601(rgb)), s);
  if (kind == 13.0) {
    float grey = luma601(rgb);
    vec3 tone = grey > (150.0 - 60.0 * s) / 255.0
        ? vec3(232.0, 226.0, 119.0) / 255.0
        : vec3(24.0, 24.0, 28.0) / 255.0;
    return mix(rgb, tone, 0.35 + 0.65 * s);
  }
  if (kind == 15.0) {
    vec3 outRgb = librarySaturation(rgb, 1.0 - 0.85 * s);
    outRgb = libraryCurve3All(outRgb, 0.0, 0.5 + 0.06 * s, 1.0);
    float aspect = op.z > 0.0 ? op.z : 16.0 / 9.0;
    float angle = 3.14159265 / (7.0 - 3.5 * s);
    vec2 d = vec2((frameUv.x - 0.5) * aspect, frameUv.y - 0.5);
    float corner = sqrt(aspect * aspect / 4.0 + 0.25);
    float c = cos(angle * length(d) / corner);
    return applyVignette(outRgb, c * c * c * c);
  }
  if (kind == 19.0) {
    vec3 surround = librarySaturation(rgb, 1.0 - 0.92 * s);
    vec2 d = vec2((frameUv.x - 0.5) / 0.40, (frameUv.y - 0.52) / 0.44);
    float mask = clamp(1.6 - 2.2 * length(d), 0.0, 1.0);
    return mix(rgb, libraryMaskedMerge(surround, rgb, mask),
        0.35 + 0.65 * s);
  }
  if (kind == 21.0) {
    vec3 outRgb = libraryCurve3All(rgb, 0.16 * s, 0.5 + 0.04 * s,
        1.0 - 0.08 * s);
    float lightness = (max(outRgb.r, max(outRgb.g, outRgb.b)) +
        min(outRgb.r, min(outRgb.g, outRgb.b))) / 2.0;
    float weight = 1.0 - abs(lightness - 0.5);
    outRgb = clamp(outRgb + vec3(0.698 * 0.065, 0.698 * 0.015,
        -0.698 * 0.065) * s * weight, 0.0, 1.0);
    float amp = floor(4.0 + 14.0 * s + 0.5) / 255.0;
    return clamp(outRgb + grainNoise(pixel, 7.0) * amp, 0.0, 1.0);
  }
  if (kind == 22.0) {
    return clamp(vec3(
        (1.0 - 0.607 * s) * rgb.r + 0.769 * s * rgb.g + 0.189 * s * rgb.b,
        0.349 * s * rgb.r + (1.0 - 0.314 * s) * rgb.g + 0.168 * s * rgb.b,
        0.272 * s * rgb.r + 0.534 * s * rgb.g + (1.0 - 0.869 * s) * rgb.b),
        0.0, 1.0);
  }
  if (kind == 23.0) {
    float grey = luma601(rgb);
    vec3 tone = vec3(24.0 / 255.0 + grey * 0.82,
        24.0 / 255.0 + grey * 0.79, 28.0 / 255.0 + grey * 0.36);
    return mix(rgb, tone, s);
  }
  if (kind == 26.0) {
    return vec3(
        libraryCurve3(rgb.r, 0.08 * s, 0.55, 1.0 - 0.05 * s),
        libraryCurve3(rgb.g, 0.0, 0.5 - 0.05 * s, 1.0),
        libraryCurve3(rgb.b, 0.12 * s, 0.5 + 0.06 * s, 1.0 - 0.1 * s));
  }
  if (kind == 27.0) {
    vec3 mono = librarySaturation(rgb, 1.0 - s);
    return libraryCurve4All(mono, 0.25, 0.75,
        0.25 - 0.09 * s, 0.75 + 0.09 * s);
  }
  return rgb;
}

vec3 libraryPrefix(vec2 uv, float upto, vec2 frameUv, vec2 pixel,
    float preStages) {
  vec3 rgb = stagedColour(uv, preStages);
  for (int i = 0; i < 4; i++) {
    if (float(i) >= upto) break;
    vec4 op = libraryOpAt(float(i));
    if (!libraryIsSpatial(op.x)) {
      rgb = libraryPointOp(rgb, op, frameUv, pixel);
    }
  }
  return rgb;
}

vec3 libraryGaussian(vec2 uv, float sigma, float upto, vec2 frameUv,
    vec2 pixel, float preStages) {
  if (sigma <= 0.01) {
    return libraryPrefix(uv, upto, frameUv, pixel, preStages);
  }
  vec2 stepUv = (sigma * 0.5) / uTextureSize;
  vec2 frameStep = vec2(1.0 / (uCrop.z * uTextureSize.x), 1.0 / (uCrop.w * uTextureSize.y)) * sigma * 0.5;
  vec3 sum = vec3(0.0);
  float weightSum = 0.0;
  for (int j = -6; j <= 6; j++) {
    for (int i = -6; i <= 6; i++) {
      float w = exp(-float(i * i + j * j) / 8.0);
      vec2 tapUv = clamp(uv + vec2(float(i), float(j)) * stepUv,
          (uCrop.xy + 0.5 / uTextureSize), (uCrop.xy + uCrop.zw - 0.5 / uTextureSize));
      sum += w * libraryPrefix(tapUv, upto,
          frameUv + vec2(float(i), float(j)) * frameStep,
          pixel + vec2(float(i), float(j)) * sigma * 0.5, preStages);
      weightSum += w;
    }
  }
  return sum / weightSum;
}

// Sobel magnitude: x = luma, yzw = per-channel.
vec4 libraryEdge(vec2 uv, float upto, vec2 frameUv, vec2 pixel,
    float preStages) {
  vec2 stepUv = 1.0 / uTextureSize;
  vec3 t00 = libraryPrefix(uv + vec2(-stepUv.x, -stepUv.y), upto, frameUv, pixel, preStages);
  vec3 t10 = libraryPrefix(uv + vec2(0.0, -stepUv.y), upto, frameUv, pixel, preStages);
  vec3 t20 = libraryPrefix(uv + vec2(stepUv.x, -stepUv.y), upto, frameUv, pixel, preStages);
  vec3 t01 = libraryPrefix(uv + vec2(-stepUv.x, 0.0), upto, frameUv, pixel, preStages);
  vec3 t21 = libraryPrefix(uv + vec2(stepUv.x, 0.0), upto, frameUv, pixel, preStages);
  vec3 t02 = libraryPrefix(uv + vec2(-stepUv.x, stepUv.y), upto, frameUv, pixel, preStages);
  vec3 t12 = libraryPrefix(uv + vec2(0.0, stepUv.y), upto, frameUv, pixel, preStages);
  vec3 t22 = libraryPrefix(uv + vec2(stepUv.x, stepUv.y), upto, frameUv, pixel, preStages);
  vec3 gx = (t20 + 2.0 * t21 + t22) - (t00 + 2.0 * t01 + t02);
  vec3 gy = (t02 + 2.0 * t12 + t22) - (t00 + 2.0 * t10 + t20);
  vec3 channelMag = sqrt(gx * gx + gy * gy) / 4.0;
  float lumaGx = luma601(gx);
  float lumaGy = luma601(gy);
  float mag = sqrt(lumaGx * lumaGx + lumaGy * lumaGy) / 4.0;
  return vec4(mag, channelMag);
}

float libraryGate(float mag, float low, float high) {
  float t = clamp((mag - low) / (high - low), 0.0, 1.0);
  return t * t * (3.0 - 2.0 * t);
}

// Export screen presets compile to blend=all_mode=screen
// with all_opacity = 1 - effectShare on yuv420p: FFmpeg
// screens each YUV plane and all_opacity scales the
// screened result toward the top (original) input, so the
// mix factor here is 1 - opacity (measured slice H).
vec3 libraryScreen(vec3 base, vec3 fx, float opacity) {
  vec3 a = libraryToYuv(base);
  vec3 b = libraryToYuv(clamp(fx, 0.0, 1.0));
  vec3 screened = 1.0 - (1.0 - a) * (1.0 - b);
  return libraryFromYuv(mix(a, screened, 1.0 - opacity));
}

vec3 applyLibrary(vec3 centre, vec2 uv, vec2 frameUv, vec2 pixel,
    float preStages) {
  vec3 rgb = centre;
  vec2 texelUv = 1.0 / uTextureSize;
  for (int i = 0; i < 4; i++) {
    if (float(i) >= uLibraryControl.x) break;
    vec4 op = libraryOpAt(float(i));
    float kind = op.x;
    float s = clamp(op.y, 0.0, 1.0);
    float upto = float(i);
    if (!libraryIsSpatial(kind)) {
      rgb = libraryPointOp(rgb, op, frameUv, pixel);
      continue;
    }
    vec3 base = libraryPrefix(uv, upto, frameUv, pixel, preStages);
    if (kind == 1.0) {
      float dx = floor(14.0 * s + 0.5);
      float r = libraryPrefix(uv - vec2(dx * texelUv.x, 0.0), upto,
          frameUv, pixel, preStages).r;
      float b = libraryPrefix(uv + vec2(dx * texelUv.x, 0.0), upto,
          frameUv, pixel, preStages).b;
      rgb = vec3(r, base.g, b);
    } else if (kind == 2.0 || kind == 25.0) {
      // FFmpeg pixelize box-averages the block (slice H).
      float block = floor((kind == 2.0 ? 2.0 + 30.0 * s : 3.0 + 9.0 * s) + 0.5);
      vec2 cellOrigin = floor(pixel / block) * block;
      vec3 cellSum = vec3(0.0);
      float cellCount = 0.0;
      for (int j = 0; j < 32; j++) {
        if (float(j) >= block) break;
        for (int i = 0; i < 32; i++) {
          if (float(i) >= block) break;
          vec2 tapPixel = cellOrigin + vec2(float(i), float(j)) + 0.5;
          vec2 tapUv = clamp(uv + (tapPixel - pixel) * texelUv,
              uCrop.xy + 0.5 / uTextureSize,
              uCrop.xy + uCrop.zw - 0.5 / uTextureSize);
          cellSum += libraryPrefix(tapUv, upto, frameUv, pixel, preStages);
          cellCount += 1.0;
        }
      }
      vec3 cell = cellSum / max(cellCount, 1.0);
      if (kind == 2.0) {
        rgb = cell;
      } else {
        float v = libraryCurve4(luma601(cell), 0.45, 0.55,
            0.45 - 0.2 * s, 0.55 + 0.2 * s);
        rgb = vec3(v);
      }
    } else if (kind == 3.0) {
      float mag = libraryEdge(uv, upto, frameUv, pixel, preStages).x;
      float edge = libraryGate(mag, 0.12 - 0.08 * s, 0.35 - 0.2 * s);
      rgb = vec3(1.0 - edge);
    } else if (kind == 4.0) {
      vec4 e = libraryEdge(uv, upto, frameUv, pixel, preStages);
      float low = 0.1 - 0.06 * s;
      float high = 0.3 - 0.18 * s;
      rgb = clamp(vec3(libraryGate(e.y, low, high) * (1.0 + 0.6 * s),
          libraryGate(e.z, low, high) * (1.0 + 0.4 * s),
          libraryGate(e.w, low, high) * (1.0 + 0.8 * s)), 0.0, 1.0);
    } else if (kind == 8.0) {
      vec3 blurred = libraryGaussian(uv, 1.0, upto, frameUv, pixel, preStages);
      rgb = clamp(base + (0.4 + 1.6 * s) * (base - blurred), 0.0, 1.0);
    } else if (kind == 9.0) {
      bool soft = op.z > 0.5;
      vec3 blurred = libraryGaussian(uv, soft ? 3.0 + 12.0 * s : 4.0 + 16.0 * s,
          upto, frameUv, pixel, preStages);
      rgb = libraryScreen(base, blurred, soft ? 0.2 + 0.5 * s : 0.25 + 0.55 * s);
    } else if (kind == 12.0) {
      vec3 blurred = librarySaturation(
          libraryGaussian(uv, 8.0 + 30.0 * s, upto, frameUv, pixel, preStages),
          1.0 + 0.5 * s);
      rgb = libraryScreen(base, blurred, 0.2 + 0.5 * s);
    } else if (kind == 10.0 || kind == 11.0 || kind == 17.0) {
      float mag = libraryEdge(uv, upto, frameUv, pixel, preStages).x;
      if (kind == 17.0) {
        float line = mag > (90.0 - 60.0 * s) / 255.0 ? 1.0 : 0.0;
        rgb = libraryScreen(base, vec3(line, line, line * 200.0 / 255.0),
            0.35 + 0.6 * s);
      } else {
        float edge = libraryGate(mag, 0.1 - 0.06 * s, 0.3 - 0.18 * s);
        rgb = kind == 10.0
            ? libraryScreen(base, vec3(edge * (1.0 + 0.8 * s)), 0.35 + 0.6 * s)
            : libraryScreen(base, edge * vec3(0.91, 0.89, 0.47), 0.4 + 0.6 * s);
      }
    } else if (kind == 14.0 || kind == 16.0) {
      vec4 e = libraryEdge(uv, upto, frameUv, pixel, preStages);
      vec3 fx = kind == 14.0
          ? e.yzw * 1.5
          : vec3(e.y * (1.0 + 0.7 * s), e.z * (1.0 + 0.25 * s),
              e.w * (1.0 - 0.4 * s));
      rgb = libraryScreen(base, fx, kind == 14.0 ? 0.25 + 0.55 * s : 0.3 + 0.6 * s);
    } else if (kind == 18.0) {
      vec3 blurred = libraryGaussian(uv, 4.0 + 16.0 * s, upto, frameUv, pixel, preStages);
      vec2 d = vec2((frameUv.x - 0.5) / 0.42, (frameUv.y - 0.52) / 0.46);
      float mask = clamp(1.6 - 2.2 * length(d), 0.0, 1.0);
      rgb = mix(base, libraryMaskedMerge(blurred, base, mask),
          0.35 + 0.65 * s);
    } else if (kind == 20.0) {
      vec3 outRgb = librarySaturation(base, 1.0 + 0.6 * s);
      outRgb = libraryCurve4All(outRgb, 0.25, 0.75,
          0.25 - 0.05 * s, 0.75 + 0.05 * s);
      vec3 blurred = libraryGaussian(uv, 1.0, upto, frameUv, pixel, preStages);
      float delta = 0.7 * s * (luma601(base) - luma601(blurred));
      rgb = clamp(outRgb + delta, 0.0, 1.0);
    } else if (kind == 24.0) {
      float left = 0.06 * s / (1.0 + 0.12 * s);
      float right = (0.06 * s + 1.0) / (1.0 + 0.12 * s);
      float top = 0.05 * s / (1.0 + 0.22 * s);
      float bottom = (0.05 * s + 1.0) / (1.0 + 0.22 * s);
      if (frameUv.x < left || frameUv.x > right ||
          frameUv.y < top || frameUv.y > bottom) {
        rgb = vec3(1.0);
      } else {
        vec2 srcFrameUv = vec2((frameUv.x - left) / (right - left),
            (frameUv.y - top) / (bottom - top));
        vec2 srcUv = uCrop.xy + srcFrameUv * uCrop.zw;
        rgb = libraryPrefix(srcUv, upto, srcFrameUv, pixel, preStages);
      }
    } else {
      rgb = base;
    }
  }
  return rgb;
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
    if (uLibraryControl.x > 0.5) {
      fg = applyLibrary(fg, sampleUv, frameUv,
          frameUv * uTextureSize, preStages);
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
uniform vec4 uLibraryControl;
uniform vec4 uLibrary0;
uniform vec4 uLibrary1;
uniform vec4 uLibrary2;
uniform vec4 uLibrary3;
uniform sampler2D uTex0Stage;
uniform sampler2D uTex1PostLut;

layout(location = 0) out vec4 fragColor;

vec3 sampleGradeLut(vec3 rgb) {
  float size = uPost.w;
  vec3 scaled = clamp(rgb, 0.0, 1.0) * (size - 1.0);
  float b0 = floor(scaled.b);
  float bf = scaled.b - b0;
  float b1 = min(b0 + 1.0, size - 1.0);
  // Slice H two-lattice split (see base shader).
  float halfOffset = 0.0;
  float rows = size;
  if (uLibraryControl.y > 0.5) {
    rows = size * 3.0;
    vec2 marginUv0 = vec2((b0 * size + scaled.r + 0.5) / (size * size),
        (scaled.g + 0.5) / rows + 2.0 / 3.0);
    vec2 marginUv1 = vec2((b1 * size + scaled.r + 0.5) / (size * size),
        (scaled.g + 0.5) / rows + 2.0 / 3.0);
    float margin = mix(texture(uTex1PostLut, marginUv0).r,
        texture(uTex1PostLut, marginUv1).r, bf);
    if (margin >= 0.5) halfOffset = 1.0 / 3.0;
  }
  vec2 uv0 = vec2((b0 * size + scaled.r + 0.5) / (size * size),
      (scaled.g + 0.5) / rows + halfOffset);
  vec2 uv1 = vec2((b1 * size + scaled.r + 0.5) / (size * size),
      (scaled.g + 0.5) / rows + halfOffset);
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

// Cross-patch NLM denoise (slice H, see base shader).
vec3 bilateralInput(vec2 uv, vec3 centre) {
  vec2 stepUv = 1.0 / uSize;
  vec3 patchCentre[5];
  patchCentre[0] = centre;
  patchCentre[1] =
      texture(uTex0Stage, clamp(uv + vec2(stepUv.x, 0.0), 0.0, 1.0)).rgb;
  patchCentre[2] =
      texture(uTex0Stage, clamp(uv - vec2(stepUv.x, 0.0), 0.0, 1.0)).rgb;
  patchCentre[3] =
      texture(uTex0Stage, clamp(uv + vec2(0.0, stepUv.y), 0.0, 1.0)).rgb;
  patchCentre[4] =
      texture(uTex0Stage, clamp(uv - vec2(0.0, stepUv.y), 0.0, 1.0)).rgb;
  vec3 sum = vec3(0.0);
  float weightSum = 0.0;
  for (int j = -6; j <= 6; j++) {
    for (int i = -6; i <= 6; i++) {
      vec2 tapUv = clamp(
          uv + vec2(float(i), float(j)) * stepUv, 0.0, 1.0);
      vec3 tap = texture(uTex0Stage, tapUv).rgb;
      float dist = 0.0;
      vec3 d0 = tap - patchCentre[0];
      dist += dot(d0, d0);
      vec3 d1 = texture(uTex0Stage,
                  clamp(tapUv + vec2(stepUv.x, 0.0), 0.0, 1.0))
              .rgb -
          patchCentre[1];
      dist += dot(d1, d1);
      vec3 d2 = texture(uTex0Stage,
                  clamp(tapUv - vec2(stepUv.x, 0.0), 0.0, 1.0))
              .rgb -
          patchCentre[2];
      dist += dot(d2, d2);
      vec3 d3 = texture(uTex0Stage,
                  clamp(tapUv + vec2(0.0, stepUv.y), 0.0, 1.0))
              .rgb -
          patchCentre[3];
      dist += dot(d3, d3);
      vec3 d4 = texture(uTex0Stage,
                  clamp(tapUv - vec2(0.0, stepUv.y), 0.0, 1.0))
              .rgb -
          patchCentre[4];
      dist += dot(d4, d4);
      dist /= 5.0;
      float w = exp(-float(i * i + j * j) / 72.0) *
          exp(-dist / (6.0 * uDenoise.y * uDenoise.y));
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

// Slice H library-stack ops (see LibraryPreviewOp in Dart;
// identical math to applyLibraryOps). uLibraryControl.x is
// the op count; uLibrary0..3 = (kind, strength, param, 0).
vec4 libraryOpAt(float i) {
  if (i < 0.5) return uLibrary0;
  if (i < 1.5) return uLibrary1;
  if (i < 2.5) return uLibrary2;
  return uLibrary3;
}

bool libraryIsSpatial(float kind) {
  return kind == 1.0 || kind == 2.0 || kind == 3.0 || kind == 4.0 ||
      kind == 8.0 || kind == 9.0 || kind == 10.0 || kind == 11.0 ||
      kind == 12.0 || kind == 14.0 || kind == 16.0 || kind == 17.0 ||
      kind == 18.0 || kind == 20.0 || kind == 24.0 || kind == 25.0;
}

vec3 librarySaturation(vec3 rgb, float factor) {
  if (factor == 1.0) return rgb;
  float y = 16.0 / 255.0 + (219.0 / 255.0) * luma601(rgb);
  float cb = 128.0 / 255.0 + (224.0 / 255.0) *
      (-0.168736 * rgb.r - 0.331264 * rgb.g + 0.5 * rgb.b);
  float cr = 128.0 / 255.0 + (224.0 / 255.0) *
      (0.5 * rgb.r - 0.418688 * rgb.g - 0.081312 * rgb.b);
  cb = 128.0 / 255.0 + (cb - 128.0 / 255.0) * factor;
  cr = 128.0 / 255.0 + (cr - 128.0 / 255.0) * factor;
  float yy = (y - 16.0 / 255.0) * (255.0 / 219.0);
  float uu = (cb - 128.0 / 255.0) * (255.0 / 224.0);
  float vv = (cr - 128.0 / 255.0) * (255.0 / 224.0);
  return clamp(vec3(yy + 1.402 * vv,
      yy - 0.344136 * uu - 0.714136 * vv, yy + 1.772 * uu), 0.0, 1.0);
}


vec3 libraryToYuv(vec3 rgb) {
  return vec3(16.0 / 255.0 + (219.0 / 255.0) * luma601(rgb),
      128.0 / 255.0 + (224.0 / 255.0) *
          (-0.168736 * rgb.r - 0.331264 * rgb.g + 0.5 * rgb.b),
      128.0 / 255.0 + (224.0 / 255.0) *
          (0.5 * rgb.r - 0.418688 * rgb.g - 0.081312 * rgb.b));
}

vec3 libraryFromYuv(vec3 yuv) {
  float yy = (yuv.x - 16.0 / 255.0) * (255.0 / 219.0);
  float uu = (yuv.y - 128.0 / 255.0) * (255.0 / 224.0);
  float vv = (yuv.z - 128.0 / 255.0) * (255.0 / 224.0);
  return clamp(vec3(yy + 1.402 * vv,
      yy - 0.344136 * uu - 0.714136 * vv, yy + 1.772 * uu), 0.0, 1.0);
}

// FFmpeg maskedmerge with a grey mask on yuv420p (measured
// slice H): luma merges by mask (white = centre), chroma
// planes average the two inputs (the grey mask carries no
// chroma), so this is not an RGB merge.
vec3 libraryMaskedMerge(vec3 surround, vec3 centre, float mask) {
  vec3 a = libraryToYuv(surround);
  vec3 b = libraryToYuv(centre);
  return libraryFromYuv(vec3(mix(a.x, b.x, mask),
      (a.y + b.y) * 0.5, (a.z + b.z) * 0.5));
}

float libraryCurve3(float v, float y0, float y1, float y2) {
  float x = clamp(v, 0.0, 1.0);
  return x < 0.5 ? mix(y0, y1, x * 2.0) : mix(y1, y2, x * 2.0 - 1.0);
}

vec3 libraryCurve3All(vec3 rgb, float y0, float y1, float y2) {
  return vec3(libraryCurve3(rgb.r, y0, y1, y2),
      libraryCurve3(rgb.g, y0, y1, y2), libraryCurve3(rgb.b, y0, y1, y2));
}

float libraryCurve4(float v, float x1, float x2, float y1, float y2) {
  float x = clamp(v, 0.0, 1.0);
  if (x < x1) return mix(0.0, y1, x / x1);
  if (x < x2) return mix(y1, y2, (x - x1) / (x2 - x1));
  return mix(y2, 1.0, (x - x2) / (1.0 - x2));
}

vec3 libraryCurve4All(vec3 rgb, float x1, float x2, float y1, float y2) {
  return vec3(libraryCurve4(rgb.r, x1, x2, y1, y2),
      libraryCurve4(rgb.g, x1, x2, y1, y2),
      libraryCurve4(rgb.b, x1, x2, y1, y2));
}

// Measured pseudocolor=turbo ramp on yuv420p grey input
// (17 points over luma 0..1, slice H; export stream format).
vec3 libraryThermal(float t) {
  float pos = clamp(t, 0.0, 1.0) * 16.0;
  float i = min(floor(pos), 15.0);
  float f = pos - i;
  vec3 a;
  vec3 b;
  if (i < 0.5) { a = vec3(47, 38, 132); b = vec3(54, 79, 196); }
  else if (i < 1.5) { a = vec3(54, 79, 196); b = vec3(46, 118, 226); }
  else if (i < 2.5) { a = vec3(46, 118, 226); b = vec3(34, 161, 223); }
  else if (i < 3.5) { a = vec3(34, 161, 223); b = vec3(26, 200, 196); }
  else if (i < 4.5) { a = vec3(26, 200, 196); b = vec3(33, 232, 154); }
  else if (i < 5.5) { a = vec3(33, 232, 154); b = vec3(54, 253, 116); }
  else if (i < 6.5) { a = vec3(54, 253, 116); b = vec3(90, 255, 81); }
  else if (i < 7.5) { a = vec3(90, 255, 81); b = vec3(134, 255, 56); }
  else if (i < 8.5) { a = vec3(134, 255, 56); b = vec3(176, 238, 42); }
  else if (i < 9.5) { a = vec3(176, 238, 42); b = vec3(207, 212, 38); }
  else if (i < 10.5) { a = vec3(207, 212, 38); b = vec3(224, 175, 32); }
  else if (i < 11.5) { a = vec3(224, 175, 32); b = vec3(223, 132, 25); }
  else if (i < 12.5) { a = vec3(223, 132, 25); b = vec3(211, 88, 13); }
  else if (i < 13.5) { a = vec3(211, 88, 13); b = vec3(194, 49, 1); }
  else if (i < 14.5) { a = vec3(194, 49, 1); b = vec3(172, 17, 0); }
  else { a = vec3(172, 17, 0); b = vec3(150, 0, 0); }
  return mix(a, b, f) / 255.0;
}

vec3 libraryPointOp(vec3 rgb, vec4 op, vec2 frameUv, vec2 pixel) {
  float kind = op.x;
  float s = clamp(op.y, 0.0, 1.0);
  if (kind == 5.0) {
    float step = floor(64.0 * s + 8.0 + 0.5);
    return floor(clamp(rgb, 0.0, 1.0) * 255.0 / step) * step / 255.0;
  }
  if (kind == 6.0) return rgb + (1.0 - 2.0 * rgb) * s;
  if (kind == 7.0) return mix(rgb, libraryThermal(luma601(rgb)), s);
  if (kind == 13.0) {
    float grey = luma601(rgb);
    vec3 tone = grey > (150.0 - 60.0 * s) / 255.0
        ? vec3(232.0, 226.0, 119.0) / 255.0
        : vec3(24.0, 24.0, 28.0) / 255.0;
    return mix(rgb, tone, 0.35 + 0.65 * s);
  }
  if (kind == 15.0) {
    vec3 outRgb = librarySaturation(rgb, 1.0 - 0.85 * s);
    outRgb = libraryCurve3All(outRgb, 0.0, 0.5 + 0.06 * s, 1.0);
    float aspect = op.z > 0.0 ? op.z : 16.0 / 9.0;
    float angle = 3.14159265 / (7.0 - 3.5 * s);
    vec2 d = vec2((frameUv.x - 0.5) * aspect, frameUv.y - 0.5);
    float corner = sqrt(aspect * aspect / 4.0 + 0.25);
    float c = cos(angle * length(d) / corner);
    return applyVignette(outRgb, c * c * c * c);
  }
  if (kind == 19.0) {
    vec3 surround = librarySaturation(rgb, 1.0 - 0.92 * s);
    vec2 d = vec2((frameUv.x - 0.5) / 0.40, (frameUv.y - 0.52) / 0.44);
    float mask = clamp(1.6 - 2.2 * length(d), 0.0, 1.0);
    return mix(rgb, libraryMaskedMerge(surround, rgb, mask),
        0.35 + 0.65 * s);
  }
  if (kind == 21.0) {
    vec3 outRgb = libraryCurve3All(rgb, 0.16 * s, 0.5 + 0.04 * s,
        1.0 - 0.08 * s);
    float lightness = (max(outRgb.r, max(outRgb.g, outRgb.b)) +
        min(outRgb.r, min(outRgb.g, outRgb.b))) / 2.0;
    float weight = 1.0 - abs(lightness - 0.5);
    outRgb = clamp(outRgb + vec3(0.698 * 0.065, 0.698 * 0.015,
        -0.698 * 0.065) * s * weight, 0.0, 1.0);
    float amp = floor(4.0 + 14.0 * s + 0.5) / 255.0;
    return clamp(outRgb + grainNoise(pixel, 7.0) * amp, 0.0, 1.0);
  }
  if (kind == 22.0) {
    return clamp(vec3(
        (1.0 - 0.607 * s) * rgb.r + 0.769 * s * rgb.g + 0.189 * s * rgb.b,
        0.349 * s * rgb.r + (1.0 - 0.314 * s) * rgb.g + 0.168 * s * rgb.b,
        0.272 * s * rgb.r + 0.534 * s * rgb.g + (1.0 - 0.869 * s) * rgb.b),
        0.0, 1.0);
  }
  if (kind == 23.0) {
    float grey = luma601(rgb);
    vec3 tone = vec3(24.0 / 255.0 + grey * 0.82,
        24.0 / 255.0 + grey * 0.79, 28.0 / 255.0 + grey * 0.36);
    return mix(rgb, tone, s);
  }
  if (kind == 26.0) {
    return vec3(
        libraryCurve3(rgb.r, 0.08 * s, 0.55, 1.0 - 0.05 * s),
        libraryCurve3(rgb.g, 0.0, 0.5 - 0.05 * s, 1.0),
        libraryCurve3(rgb.b, 0.12 * s, 0.5 + 0.06 * s, 1.0 - 0.1 * s));
  }
  if (kind == 27.0) {
    vec3 mono = librarySaturation(rgb, 1.0 - s);
    return libraryCurve4All(mono, 0.25, 0.75,
        0.25 - 0.09 * s, 0.75 + 0.09 * s);
  }
  return rgb;
}

vec3 libraryPrefix(vec2 uv, float upto, vec2 frameUv, vec2 pixel,
    float preStages) {
  vec3 rgb = texture(uTex0Stage, clamp(uv, 0.0, 1.0)).rgb;
  for (int i = 0; i < 4; i++) {
    if (float(i) >= upto) break;
    vec4 op = libraryOpAt(float(i));
    if (!libraryIsSpatial(op.x)) {
      rgb = libraryPointOp(rgb, op, frameUv, pixel);
    }
  }
  return rgb;
}

vec3 libraryGaussian(vec2 uv, float sigma, float upto, vec2 frameUv,
    vec2 pixel, float preStages) {
  if (sigma <= 0.01) {
    return libraryPrefix(uv, upto, frameUv, pixel, preStages);
  }
  vec2 stepUv = (sigma * 0.5) / uSize;
  vec2 frameStep = (1.0 / uSize) * sigma * 0.5;
  vec3 sum = vec3(0.0);
  float weightSum = 0.0;
  for (int j = -6; j <= 6; j++) {
    for (int i = -6; i <= 6; i++) {
      float w = exp(-float(i * i + j * j) / 8.0);
      vec2 tapUv = clamp(uv + vec2(float(i), float(j)) * stepUv,
          vec2(0.0), vec2(1.0));
      sum += w * libraryPrefix(tapUv, upto,
          frameUv + vec2(float(i), float(j)) * frameStep,
          pixel + vec2(float(i), float(j)) * sigma * 0.5, preStages);
      weightSum += w;
    }
  }
  return sum / weightSum;
}

// Sobel magnitude: x = luma, yzw = per-channel.
vec4 libraryEdge(vec2 uv, float upto, vec2 frameUv, vec2 pixel,
    float preStages) {
  vec2 stepUv = 1.0 / uSize;
  vec3 t00 = libraryPrefix(uv + vec2(-stepUv.x, -stepUv.y), upto, frameUv, pixel, preStages);
  vec3 t10 = libraryPrefix(uv + vec2(0.0, -stepUv.y), upto, frameUv, pixel, preStages);
  vec3 t20 = libraryPrefix(uv + vec2(stepUv.x, -stepUv.y), upto, frameUv, pixel, preStages);
  vec3 t01 = libraryPrefix(uv + vec2(-stepUv.x, 0.0), upto, frameUv, pixel, preStages);
  vec3 t21 = libraryPrefix(uv + vec2(stepUv.x, 0.0), upto, frameUv, pixel, preStages);
  vec3 t02 = libraryPrefix(uv + vec2(-stepUv.x, stepUv.y), upto, frameUv, pixel, preStages);
  vec3 t12 = libraryPrefix(uv + vec2(0.0, stepUv.y), upto, frameUv, pixel, preStages);
  vec3 t22 = libraryPrefix(uv + vec2(stepUv.x, stepUv.y), upto, frameUv, pixel, preStages);
  vec3 gx = (t20 + 2.0 * t21 + t22) - (t00 + 2.0 * t01 + t02);
  vec3 gy = (t02 + 2.0 * t12 + t22) - (t00 + 2.0 * t10 + t20);
  vec3 channelMag = sqrt(gx * gx + gy * gy) / 4.0;
  float lumaGx = luma601(gx);
  float lumaGy = luma601(gy);
  float mag = sqrt(lumaGx * lumaGx + lumaGy * lumaGy) / 4.0;
  return vec4(mag, channelMag);
}

float libraryGate(float mag, float low, float high) {
  float t = clamp((mag - low) / (high - low), 0.0, 1.0);
  return t * t * (3.0 - 2.0 * t);
}

// Export screen presets compile to blend=all_mode=screen
// with all_opacity = 1 - effectShare on yuv420p: FFmpeg
// screens each YUV plane and all_opacity scales the
// screened result toward the top (original) input, so the
// mix factor here is 1 - opacity (measured slice H).
vec3 libraryScreen(vec3 base, vec3 fx, float opacity) {
  vec3 a = libraryToYuv(base);
  vec3 b = libraryToYuv(clamp(fx, 0.0, 1.0));
  vec3 screened = 1.0 - (1.0 - a) * (1.0 - b);
  return libraryFromYuv(mix(a, screened, 1.0 - opacity));
}

vec3 applyLibrary(vec3 centre, vec2 uv, vec2 frameUv, vec2 pixel,
    float preStages) {
  vec3 rgb = centre;
  vec2 texelUv = 1.0 / uSize;
  for (int i = 0; i < 4; i++) {
    if (float(i) >= uLibraryControl.x) break;
    vec4 op = libraryOpAt(float(i));
    float kind = op.x;
    float s = clamp(op.y, 0.0, 1.0);
    float upto = float(i);
    if (!libraryIsSpatial(kind)) {
      rgb = libraryPointOp(rgb, op, frameUv, pixel);
      continue;
    }
    vec3 base = libraryPrefix(uv, upto, frameUv, pixel, preStages);
    if (kind == 1.0) {
      float dx = floor(14.0 * s + 0.5);
      float r = libraryPrefix(uv - vec2(dx * texelUv.x, 0.0), upto,
          frameUv, pixel, preStages).r;
      float b = libraryPrefix(uv + vec2(dx * texelUv.x, 0.0), upto,
          frameUv, pixel, preStages).b;
      rgb = vec3(r, base.g, b);
    } else if (kind == 2.0 || kind == 25.0) {
      // FFmpeg pixelize box-averages the block (slice H).
      float block = floor((kind == 2.0 ? 2.0 + 30.0 * s : 3.0 + 9.0 * s) + 0.5);
      vec2 cellOrigin = floor(pixel / block) * block;
      vec3 cellSum = vec3(0.0);
      float cellCount = 0.0;
      for (int j = 0; j < 32; j++) {
        if (float(j) >= block) break;
        for (int i = 0; i < 32; i++) {
          if (float(i) >= block) break;
          vec2 tapPixel = cellOrigin + vec2(float(i), float(j)) + 0.5;
          vec2 tapUv = clamp(uv + (tapPixel - pixel) * texelUv, 0.0, 1.0);
          cellSum += libraryPrefix(tapUv, upto, frameUv, pixel, preStages);
          cellCount += 1.0;
        }
      }
      vec3 cell = cellSum / max(cellCount, 1.0);
      if (kind == 2.0) {
        rgb = cell;
      } else {
        float v = libraryCurve4(luma601(cell), 0.45, 0.55,
            0.45 - 0.2 * s, 0.55 + 0.2 * s);
        rgb = vec3(v);
      }
    } else if (kind == 3.0) {
      float mag = libraryEdge(uv, upto, frameUv, pixel, preStages).x;
      float edge = libraryGate(mag, 0.12 - 0.08 * s, 0.35 - 0.2 * s);
      rgb = vec3(1.0 - edge);
    } else if (kind == 4.0) {
      vec4 e = libraryEdge(uv, upto, frameUv, pixel, preStages);
      float low = 0.1 - 0.06 * s;
      float high = 0.3 - 0.18 * s;
      rgb = clamp(vec3(libraryGate(e.y, low, high) * (1.0 + 0.6 * s),
          libraryGate(e.z, low, high) * (1.0 + 0.4 * s),
          libraryGate(e.w, low, high) * (1.0 + 0.8 * s)), 0.0, 1.0);
    } else if (kind == 8.0) {
      vec3 blurred = libraryGaussian(uv, 1.0, upto, frameUv, pixel, preStages);
      rgb = clamp(base + (0.4 + 1.6 * s) * (base - blurred), 0.0, 1.0);
    } else if (kind == 9.0) {
      bool soft = op.z > 0.5;
      vec3 blurred = libraryGaussian(uv, soft ? 3.0 + 12.0 * s : 4.0 + 16.0 * s,
          upto, frameUv, pixel, preStages);
      rgb = libraryScreen(base, blurred, soft ? 0.2 + 0.5 * s : 0.25 + 0.55 * s);
    } else if (kind == 12.0) {
      vec3 blurred = librarySaturation(
          libraryGaussian(uv, 8.0 + 30.0 * s, upto, frameUv, pixel, preStages),
          1.0 + 0.5 * s);
      rgb = libraryScreen(base, blurred, 0.2 + 0.5 * s);
    } else if (kind == 10.0 || kind == 11.0 || kind == 17.0) {
      float mag = libraryEdge(uv, upto, frameUv, pixel, preStages).x;
      if (kind == 17.0) {
        float line = mag > (90.0 - 60.0 * s) / 255.0 ? 1.0 : 0.0;
        rgb = libraryScreen(base, vec3(line, line, line * 200.0 / 255.0),
            0.35 + 0.6 * s);
      } else {
        float edge = libraryGate(mag, 0.1 - 0.06 * s, 0.3 - 0.18 * s);
        rgb = kind == 10.0
            ? libraryScreen(base, vec3(edge * (1.0 + 0.8 * s)), 0.35 + 0.6 * s)
            : libraryScreen(base, edge * vec3(0.91, 0.89, 0.47), 0.4 + 0.6 * s);
      }
    } else if (kind == 14.0 || kind == 16.0) {
      vec4 e = libraryEdge(uv, upto, frameUv, pixel, preStages);
      vec3 fx = kind == 14.0
          ? e.yzw * 1.5
          : vec3(e.y * (1.0 + 0.7 * s), e.z * (1.0 + 0.25 * s),
              e.w * (1.0 - 0.4 * s));
      rgb = libraryScreen(base, fx, kind == 14.0 ? 0.25 + 0.55 * s : 0.3 + 0.6 * s);
    } else if (kind == 18.0) {
      vec3 blurred = libraryGaussian(uv, 4.0 + 16.0 * s, upto, frameUv, pixel, preStages);
      vec2 d = vec2((frameUv.x - 0.5) / 0.42, (frameUv.y - 0.52) / 0.46);
      float mask = clamp(1.6 - 2.2 * length(d), 0.0, 1.0);
      rgb = mix(base, libraryMaskedMerge(blurred, base, mask),
          0.35 + 0.65 * s);
    } else if (kind == 20.0) {
      vec3 outRgb = librarySaturation(base, 1.0 + 0.6 * s);
      outRgb = libraryCurve4All(outRgb, 0.25, 0.75,
          0.25 - 0.05 * s, 0.75 + 0.05 * s);
      vec3 blurred = libraryGaussian(uv, 1.0, upto, frameUv, pixel, preStages);
      float delta = 0.7 * s * (luma601(base) - luma601(blurred));
      rgb = clamp(outRgb + delta, 0.0, 1.0);
    } else if (kind == 24.0) {
      float left = 0.06 * s / (1.0 + 0.12 * s);
      float right = (0.06 * s + 1.0) / (1.0 + 0.12 * s);
      float top = 0.05 * s / (1.0 + 0.22 * s);
      float bottom = (0.05 * s + 1.0) / (1.0 + 0.22 * s);
      if (frameUv.x < left || frameUv.x > right ||
          frameUv.y < top || frameUv.y > bottom) {
        rgb = vec3(1.0);
      } else {
        vec2 srcFrameUv = vec2((frameUv.x - left) / (right - left),
            (frameUv.y - top) / (bottom - top));
        vec2 srcUv = srcFrameUv;
        rgb = libraryPrefix(srcUv, upto, srcFrameUv, pixel, preStages);
      }
    } else {
      rgb = base;
    }
  }
  return rgb;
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
  if (uLibraryControl.x > 0.5) {
    colour = applyLibrary(colour, uv, uv, FlutterFragCoord().xy, 0.0);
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
    this.libraryOps = const [],
    this.rangeLibraryOps = const [],
  });

  final colour.Mask? mask;
  final colour.ChromaKey? chromaKey;

  /// Range-effect `gblur` sigma in export-canvas pixels.
  final double rangeBlurSigma;

  /// Range-effect filter preset applied post-transform.
  final FilterPreset? rangePreset;

  /// Range-effect denoise (`nlmeans` strength
  /// [rangeDenoiseStrength]): previewed with the labelled
  /// cross-patch NLM approximation (measured vs `nlmeans`).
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

  /// Base-clip effect-library stack resolved to shader ops
  /// (slice H; empty = none). Stacks the shader cannot carry
  /// (temporal presets are filtered by the app mapping, which
  /// routes those stacks to the graph still instead) make the
  /// program unsupported with the reason.
  final List<LibraryPreviewOp> libraryOps;

  /// Effect-range library stack, carried by the whole-frame
  /// post pass (export applies it over the whole frame);
  /// without that pass the program is unsupported and the app
  /// routes to the labelled graph still.
  final List<LibraryPreviewOp> rangeLibraryOps;

  bool get isIdentity =>
      mask == null &&
      chromaKey == null &&
      rangeBlurSigma <= 0 &&
      rangePreset == null &&
      !rangeDenoise &&
      adjustmentLayers.isEmpty &&
      !adjustmentUnreadable &&
      libraryOps.isEmpty &&
      rangeLibraryOps.isEmpty;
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
    this.libraryOps = const [],
    this.rangeLibraryOps = const [],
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
  /// with the labelled cross-patch NLM approximation.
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

  /// Library stacks carried by the base shader (base clip)
  /// and whole-frame pass (range), slice H.
  final List<LibraryPreviewOp> libraryOps;
  final List<LibraryPreviewOp> rangeLibraryOps;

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
  /// lutSize); uDenoise = (denoise blend, range sigma,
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
      (preLut?.size ?? bakedGradeLutSize).toDouble(),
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
      // Post lattice size (65 for split bakes, else 49).
      (postLut?.size ?? bakedGradeLutSize).toDouble(),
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
    // Slice H library stacks + split-lattice flags:
    // uLibraryControl = (baseCount, rangeCount, preSplit,
    // postSplit), then 4 base ops as (kindIndex, strength,
    // param, 0). Range ops ride the whole-frame pass only
    // (without that pass the program is unsupported).
    floats.addAll([
      libraryOps.length.toDouble(),
      rangeLibraryOps.length.toDouble(),
      (preLut?.split ?? false) ? 1.0 : 0.0,
      (postLut?.split ?? false) ? 1.0 : 0.0,
    ]);
    for (var i = 0; i < maxLibraryPreviewOps; i++) {
      if (i < libraryOps.length) {
        final op = libraryOps[i];
        floats.addAll([op.kind.index.toDouble(), op.strength, op.param, 0.0]);
      } else {
        floats.addAll([0.0, 0.0, 0.0, 0.0]);
      }
    }
    return floats;
  }
}

/// Total float uniforms the shader declares (see layout above).
const int gpuUniformFloatCount = 26 + maxGpuColourStages * 8 + 48 + 20;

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
  for (final ops in [effects.libraryOps, effects.rangeLibraryOps]) {
    final reason = libraryStackUnsupportedReason(ops);
    if (reason != null) unsupported.add(reason);
  }
  if (effects.rangeLibraryOps.isNotEmpty && !wholeFramePost) {
    unsupported.add(
      'effect-range library stack previews over the whole '
      'frame and needs the whole-frame post pass (Impeller); '
      'the FFmpeg graph still renders the identical stack',
    );
  }
  if (effects.libraryOps.isNotEmpty || effects.rangeLibraryOps.isNotEmpty) {
    warnings.add(
      'effect library stack previews in the shader (slice H '
      'point/spatial ops measured vs the export preset '
      'fragments in docs/PREVIEW_PARITY.md); temporal '
      'presets stay on the labelled FFmpeg graph still',
    );
  }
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
    // Slice H two-lattice split when a stage can hit the
    // colorbalance pl=1 grey collapse (wheels or tint): bake
    // the smooth extension alongside so shader/CPU sampling
    // never interpolates across the discontinuity.
    final mayCollapse = group.any(
      (stage) =>
          stage.grade != null &&
          (!stage.grade!.wheels.isIdentity ||
              stage.grade!.adjustment.tint != 0),
    );
    List<double> groupOp(
      double r,
      double g,
      double b,
      bool greyBranch, {
      void Function(double margin)? onGreyMargin,
    }) {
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
                greyBranch: greyBranch,
                onGreyMargin: onGreyMargin,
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
    }

    try {
      final baked = bakeGradeLut(
        (r, g, b) => groupOp(r, g, b, true),
        // Collapse-capable grades bake at 65^3: split-lattice
        // mean error on the extreme test grade halves vs
        // 49^3 (0.76 -> 0.39/255 dense-grid, slice H).
        size: mayCollapse ? 65 : bakedGradeLutSize,
        smoothPointOp:
            mayCollapse ? (r, g, b) => groupOp(r, g, b, false) : null,
        marginOp: mayCollapse
            ? (r, g, b) {
                var margin = double.infinity;
                groupOp(r, g, b, true, onGreyMargin: (m) {
                  if (m < margin) margin = m;
                });
                return margin == double.infinity ? 0.5 : margin;
              }
            : null,
      );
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
      'denoise previews with a cross-patch non-local-means '
      'approximation of export nlmeans (measured diff in '
      'docs/PREVIEW_PARITY.md), labelled in the UI',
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
      effects.rangeLibraryOps.isNotEmpty ||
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
            rangeLibraryOps: effects.rangeLibraryOps,
          )
        : null,
    libraryOps: effects.libraryOps,
    rangeLibraryOps: effects.rangeLibraryOps,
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
  BakedGradeLut(this.size, this.rgba, this.hash, {this.split = false});

  final int size;

  /// Slice H two-lattice split: when the baked point op has
  /// the colorbalance pl=1 grey-collapse discontinuity, the
  /// strip is triple height — exact op, the same op with the
  /// grey branch disabled (smooth extension), and a margin
  /// half encoding the signed distance to the collapse
  /// boundary (grey = 0.5 + 3*margin). Sampling trilinearly
  /// interpolates the margin and picks the half by its sign,
  /// so interpolation never mixes across the discontinuity
  /// and the boundary is located inside the cell, not at the
  /// nearest entry (single-lattice bake mean error 2.17/255,
  /// max 97.7 on the extreme test grade; split measured in
  /// the parity tool).
  final bool split;

  /// Strip pixels, row-major RGBA, width size*size, height
  /// size (2*size when [split]).
  final Uint8List rgba;

  /// Content hash (cache key for the decoded texture).
  final String hash;

  int get stripWidth => size * size;
  int get stripHeight => split ? size * 3 : size;

  /// Trilinear sample in Dart, identical interpolation to the
  /// shader (for tests and the CPU whole-frame model).
  List<double> sample(double r, double g, double b) {
    if (!split) return _sampleHalf(r, g, b, 0);
    // Interpolated signed margin decides the half, exactly
    // as the shader samples the margin third.
    final margin = _sampleHalf(r, g, b, size * 2)[0];
    return _sampleHalf(r, g, b, margin < 0.5 ? 0 : size);
  }

  List<double> _sampleHalf(double r, double g, double b, int rowOffset) {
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
      final i = ((gg + rowOffset) * stripWidth + bb * size + rr) * 4;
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
/// [BakedGradeLut] lattice. When [smoothPointOp] is supplied
/// (the same op with the colorbalance grey-collapse branch
/// disabled) and any lattice entry actually collapses
/// (branch vs smooth differ by > 0.03), the bake is the
/// slice-H two-lattice split (see [BakedGradeLut.split]);
/// otherwise it is the plain single lattice.
BakedGradeLut bakeGradeLut(
  List<double> Function(double r, double g, double b) pointOp, {
  int size = bakedGradeLutSize,
  List<double> Function(double r, double g, double b)? smoothPointOp,

  /// Signed distance to the grey-collapse boundary at the
  /// lattice point (negative = collapsed); required for the
  /// split bake, ignored otherwise.
  double Function(double r, double g, double b)? marginOp,
}) {
  final entries = size * size * size;
  final branch = Float64List(entries * 3);
  final smooth = smoothPointOp == null ? null : Float64List(entries * 3);
  var anyCollapsed = false;
  for (var b = 0; b < size; b++) {
    for (var g = 0; g < size; g++) {
      for (var r = 0; r < size; r++) {
        final e = (g * size * size + b * size + r) * 3;
        final out = pointOp(r / (size - 1), g / (size - 1), b / (size - 1));
        branch.setRange(e, e + 3, out);
        if (smooth != null) {
          final alt =
              smoothPointOp!(r / (size - 1), g / (size - 1), b / (size - 1));
          smooth.setRange(e, e + 3, alt);
          for (var c = 0; c < 3; c++) {
            if ((out[c] - alt[c]).abs() > 0.03) anyCollapsed = true;
          }
        }
      }
    }
  }
  final split = smooth != null && marginOp != null && anyCollapsed;
  final rgba = Uint8List(entries * 4 * (split ? 3 : 1));
  var hash = 0x811c9dc5;
  void writeHalf(Float64List values, int rowOffset, bool flagAlpha) {
    for (var e = 0; e < entries; e++) {
      final g = (e ~/ (size * size)) + rowOffset;
      final within = e % (size * size);
      final i = (g * size * size + within) * 4;
      for (var c = 0; c < 3; c++) {
        final v = (values[e * 3 + c].clamp(0.0, 1.0) * 255).round();
        rgba[i + c] = v;
        hash = ((hash ^ v) * 0x01000193) & 0xFFFFFFFF;
      }
      var collapsed = false;
      if (flagAlpha && smooth != null) {
        for (var c = 0; c < 3; c++) {
          if ((branch[e * 3 + c] - smooth[e * 3 + c]).abs() > 0.03) {
            collapsed = true;
          }
        }
      }
      rgba[i + 3] = flagAlpha ? (collapsed ? 255 : 0) : 255;
      hash = ((hash ^ rgba[i + 3]) * 0x01000193) & 0xFFFFFFFF;
    }
  }

  writeHalf(branch, 0, false);
  if (split) {
    writeHalf(smooth, size, false);
    // Margin third: grey = 0.5 + 3 * margin (scale fitted
    // slice H: saturating margin locates the boundary best).
    final margins = Float64List(entries * 3);
    for (var b = 0; b < size; b++) {
      for (var g = 0; g < size; g++) {
        for (var r = 0; r < size; r++) {
          final e = (g * size * size + b * size + r) * 3;
          final v = 0.5 +
              3.0 * marginOp(r / (size - 1), g / (size - 1), b / (size - 1));
          margins[e] = v;
          margins[e + 1] = v;
          margins[e + 2] = v;
        }
      }
    }
    writeHalf(margins, size * 2, false);
  }
  return BakedGradeLut(
    size,
    rgba,
    hash.toRadixString(16).padLeft(8, '0'),
    split: split,
  );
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

/// Denoise model parameters for an `nlmeans` [strength]:
/// blend factor and range sigma (0..1) for the cross-patch
/// non-local-means model in shader + CPU: radius-6 (13x13)
/// candidates at spatial sigma 6 texels, candidate weight
/// from the mean squared difference over a 5-tap cross patch
/// (centre + 4 neighbours) instead of the centre pixel
/// alone — closer to nlmeans' patch comparison than the
/// slice-F bilateral. Slice H grid search against FFmpeg
/// `nlmeans` (format=yuv420p chain) on two 160x120 synthetic
/// noisy frames (uniform +-20 / Gaussian sigma 18):
/// cross-patch range sigma 0.01*s+0.01 sums mean abs diff
/// 19.75 over s6/s10/s20 x both frames vs 20.15 for the
/// slice-F bilateral (per-case: uniform 2.71/3.10/3.85 ->
/// 2.63/3.06/3.84, Gaussian 3.34/3.25/3.91 ->
/// 3.21/3.14/3.87); full 3x3 patch measured 19.89 and
/// radius-8 19.58 at much higher tap cost. Still a labelled
/// approximation, not nlmeans (recorded in
/// docs/PREVIEW_PARITY.md).
({double blend, double rangeSigma}) denoiseModelFor(double strength) {
  if (strength <= 0) return (blend: 0, rangeSigma: 0.1);
  final blend = (strength / 6).clamp(0.25, 1.0).toDouble();
  final rangeSigma = (0.01 * strength + 0.01).clamp(0.03, 0.45).toDouble();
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

/// Slice H library-stack shader preview: the app's effect
/// library presets (video/body/photo) that are point or
/// single-spatial operations preview live in the fixed
/// shader instead of routing the whole stack to the labelled
/// FFmpeg graph still. The app maps preset ids to these ops
/// (effect_library.dart `libraryPreviewOpsForStack`); export
/// still compiles the identical preset fragments, and the
/// parity tool measures representative ops against those
/// FFmpeg chains. Temporal presets (trail/echo/scroll/
/// motion differencing/pulse/strobe/glitch grain) and stacks
/// over [maxLibraryPreviewOps] or with more than one spatial
/// op stay on the labelled graph still — never faked.
///
/// Formulas mirror the export preset definitions at the same
/// strength; spatial ops sample neighbours with the point
/// ops before them in the stack applied (prefix), point ops
/// after a spatial op apply to its result. Edge/blur ops are
/// labelled approximations of FFmpeg edgedetect/gblur
/// (Sobel magnitude / 13x13 Gaussian), measured in
/// docs/PREVIEW_PARITY.md.
enum LibraryPreviewOpKind {
  none,
  rgbSplit,
  pixelate,
  sketch,
  neonEdges,
  posterize,
  invert,
  thermal,
  sharpenPop,
  dreamGlow,
  outlineGlow,
  neonOutline,
  aura,
  silhouette,
  edgePop,
  spotlight,
  rimLight,
  contourLines,
  backdropBlur,
  colourCentre,
  chromaPop,
  fadedFilm,
  sepia,
  duotone,
  instantFrame,
  halftone,
  crossProcess,
  bwContrast,
}

extension LibraryPreviewOpKindX on LibraryPreviewOpKind {
  /// True when the op samples neighbouring pixels.
  bool get isSpatial => switch (this) {
        LibraryPreviewOpKind.rgbSplit ||
        LibraryPreviewOpKind.pixelate ||
        LibraryPreviewOpKind.sketch ||
        LibraryPreviewOpKind.neonEdges ||
        LibraryPreviewOpKind.sharpenPop ||
        LibraryPreviewOpKind.dreamGlow ||
        LibraryPreviewOpKind.outlineGlow ||
        LibraryPreviewOpKind.neonOutline ||
        LibraryPreviewOpKind.aura ||
        LibraryPreviewOpKind.edgePop ||
        LibraryPreviewOpKind.rimLight ||
        LibraryPreviewOpKind.contourLines ||
        LibraryPreviewOpKind.backdropBlur ||
        LibraryPreviewOpKind.chromaPop ||
        LibraryPreviewOpKind.instantFrame ||
        LibraryPreviewOpKind.halftone =>
          true,
        _ => false,
      };
}

/// One library preset resolved for shader preview.
class LibraryPreviewOp {
  const LibraryPreviewOp(this.kind, this.strength, {this.param = 0});

  final LibraryPreviewOpKind kind;

  /// Preset strength 0..1 (same value export compiles).
  final double strength;

  /// Kind-specific parameter: dreamGlow variant (0 dream,
  /// 1 soft glow), canvas aspect for radial/border ops.
  final double param;

  @override
  bool operator ==(Object other) =>
      other is LibraryPreviewOp &&
      other.kind == kind &&
      other.strength == strength &&
      other.param == param;

  @override
  int get hashCode => Object.hash(kind, strength, param);
}

/// Fixed shader capacity for one library stack.
const int maxLibraryPreviewOps = 4;

/// Why [ops] cannot preview in the shader, or null when it
/// can (empty stack is carried trivially).
String? libraryStackUnsupportedReason(List<LibraryPreviewOp> ops) {
  if (ops.length > maxLibraryPreviewOps) {
    return 'effect library stack of ${ops.length} exceeds the '
        'shader capacity of $maxLibraryPreviewOps; the FFmpeg '
        'graph still renders the identical stack';
  }
  final spatial = ops.where((op) => op.kind.isSpatial).length;
  if (spatial > 1) {
    return 'effect library stack with $spatial spatial effects '
        'previews as the labelled FFmpeg graph still (shader '
        'carries at most one spatial library effect per stack)';
  }
  return null;
}

double _libClamp01(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);

List<double> _libClampRgb(List<double> rgb) =>
    [for (final c in rgb) _libClamp01(c)];

double _libLuma(List<double> rgb) =>
    0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2];

/// Chroma-scale (FFmpeg `hue=s=factor`) on the BT.601 chroma
/// vector, identical model to the colour-stage saturation.
List<double> _libSaturation(List<double> rgb, double factor) {
  if (factor == 1) return rgb;
  final y = 16.0 / 255.0 + (219.0 / 255.0) * _libLuma(rgb);
  var cb = 128.0 / 255.0 +
      (224.0 / 255.0) * (-0.168736 * rgb[0] - 0.331264 * rgb[1] + 0.5 * rgb[2]);
  var cr = 128.0 / 255.0 +
      (224.0 / 255.0) * (0.5 * rgb[0] - 0.418688 * rgb[1] - 0.081312 * rgb[2]);
  cb = 128.0 / 255.0 + (cb - 128.0 / 255.0) * factor;
  cr = 128.0 / 255.0 + (cr - 128.0 / 255.0) * factor;
  final yy = (y - 16.0 / 255.0) * (255.0 / 219.0);
  final uu = (cb - 128.0 / 255.0) * (255.0 / 224.0);
  final vv = (cr - 128.0 / 255.0) * (255.0 / 224.0);
  return _libClampRgb([
    yy + 1.402 * vv,
    yy - 0.344136 * uu - 0.714136 * vv,
    yy + 1.772 * uu,
  ]);
}

/// Piecewise-linear tone curve through (xs[i], ys[i]) — the
/// labelled approximation of export `curves` pchip for the
/// library presets' three/four-point curves.

List<double> _libToYuv(List<double> rgb) => [
      16 / 255 + (219 / 255) * _libLuma(rgb),
      128 / 255 +
          (224 / 255) * (-0.168736 * rgb[0] - 0.331264 * rgb[1] + 0.5 * rgb[2]),
      128 / 255 +
          (224 / 255) * (0.5 * rgb[0] - 0.418688 * rgb[1] - 0.081312 * rgb[2]),
    ];

List<double> _libFromYuv(List<double> yuv) {
  final yy = (yuv[0] - 16 / 255) * (255 / 219);
  final uu = (yuv[1] - 128 / 255) * (255 / 224);
  final vv = (yuv[2] - 128 / 255) * (255 / 224);
  return _libClampRgb([
    yy + 1.402 * vv,
    yy - 0.344136 * uu - 0.714136 * vv,
    yy + 1.772 * uu,
  ]);
}

/// FFmpeg maskedmerge with a grey mask on yuv420p (measured
/// slice H): luma merges by mask (white = centre), chroma
/// planes average the two inputs.
List<double> _libMaskedMerge(
  List<double> surround,
  List<double> centre,
  double mask,
) {
  final a = _libToYuv(surround);
  final b = _libToYuv(centre);
  return _libFromYuv([
    a[0] + (b[0] - a[0]) * mask,
    (a[1] + b[1]) / 2,
    (a[2] + b[2]) / 2,
  ]);
}

double _libCurve(double v, List<double> xs, List<double> ys) {
  final x = _libClamp01(v);
  for (var i = 1; i < xs.length; i++) {
    if (x <= xs[i]) {
      final t = (x - xs[i - 1]) / (xs[i] - xs[i - 1]);
      return ys[i - 1] + t * (ys[i] - ys[i - 1]);
    }
  }
  return ys.last;
}

List<double> _libCurveAll(List<double> rgb, List<double> xs, List<double> ys) =>
    [for (final c in rgb) _libCurve(c, xs, ys)];

/// Measured FFmpeg `pseudocolor=preset=turbo` ramp on a
/// yuv420p grey input (slice H, 17 points over luma 0..1,
/// FFmpeg 9.1; the export stream format — pseudocolor maps
/// the Y plane and ignores chroma); thermal preview
/// interpolates it by luma.
const List<List<double>> _thermalRamp = [
  [47, 38, 132],
  [54, 79, 196],
  [46, 118, 226],
  [34, 161, 223],
  [26, 200, 196],
  [33, 232, 154],
  [54, 253, 116],
  [90, 255, 81],
  [134, 255, 56],
  [176, 238, 42],
  [207, 212, 38],
  [224, 175, 32],
  [223, 132, 25],
  [211, 88, 13],
  [194, 49, 1],
  [172, 17, 0],
  [150, 0, 0],
];

List<double> _libThermal(double t) {
  final pos = _libClamp01(t) * 16;
  final i = pos.floor().clamp(0, 15);
  final f = pos - i;
  return [
    for (var c = 0; c < 3; c++)
      (_thermalRamp[i][c] * (1 - f) + _thermalRamp[i + 1][c] * f) / 255,
  ];
}

/// One point (non-spatial) library op. [frameU]/[frameV] are
/// normalised frame coordinates (radial/border ops);
/// [pixelX]/[pixelY] seed the faded-film grain hash.
List<double> applyLibraryPointOp(
  List<double> rgb,
  LibraryPreviewOp op, {
  double frameU = 0.5,
  double frameV = 0.5,
  int pixelX = 0,
  int pixelY = 0,
}) {
  final s = op.strength.clamp(0.0, 1.0).toDouble();
  switch (op.kind) {
    case LibraryPreviewOpKind.posterize:
      final step = (64 * s + 8).roundToDouble();
      return [
        for (final c in rgb)
          ((c.clamp(0.0, 1.0) * 255 / step).floor() * step) / 255,
      ];
    case LibraryPreviewOpKind.invert:
      return [for (final c in rgb) c + (1 - 2 * c) * s];
    case LibraryPreviewOpKind.thermal:
      final hot = _libThermal(_libLuma(rgb));
      return [for (var c = 0; c < 3; c++) rgb[c] + (hot[c] - rgb[c]) * s];
    case LibraryPreviewOpKind.silhouette:
      final grey = _libLuma(rgb);
      final threshold = (150 - 60 * s) / 255;
      final tone = grey > threshold
          ? const [232 / 255, 226 / 255, 119 / 255]
          : const [24 / 255, 24 / 255, 28 / 255];
      final opacity = 0.35 + 0.65 * s;
      return [
        for (var c = 0; c < 3; c++) rgb[c] + (tone[c] - rgb[c]) * opacity,
      ];
    case LibraryPreviewOpKind.spotlight:
      var out = _libSaturation(rgb, 1 - 0.85 * s);
      out = _libCurveAll(out, const [0, 0.5, 1], [0, 0.5 + 0.06 * s, 1]);
      final aspect = op.param > 0 ? op.param : 16 / 9;
      final angle = math.pi / (7 - 3.5 * s);
      final dx = (frameU - 0.5) * aspect;
      final dy = frameV - 0.5;
      final corner = math.sqrt(aspect * aspect / 4 + 0.25);
      final t = math.sqrt(dx * dx + dy * dy) / corner;
      final c = math.cos(angle * t);
      return applyVignetteRgb(out[0], out[1], out[2], c * c * c * c);
    case LibraryPreviewOpKind.colourCentre:
      final surround = _libSaturation(rgb, 1 - 0.92 * s);
      final dx = (frameU - 0.5) / 0.40;
      final dy = (frameV - 0.52) / 0.44;
      final mask = (1.6 - 2.2 * math.sqrt(dx * dx + dy * dy)).clamp(0.0, 1.0);
      final merged = _libMaskedMerge(surround, rgb, mask.toDouble());
      final opacity = 0.35 + 0.65 * s;
      return [
        for (var c = 0; c < 3; c++) rgb[c] + (merged[c] - rgb[c]) * opacity,
      ];
    case LibraryPreviewOpKind.fadedFilm:
      var out = _libCurveAll(
        rgb,
        const [0, 0.5, 1],
        [0.16 * s, 0.5 + 0.04 * s, 1 - 0.08 * s],
      );
      // colorbalance shadows/highlights approximated as a
      // lightness-weighted additive cast (labelled).
      final lightness = (out.reduce(math.max) + out.reduce(math.min)) / 2;
      final weight = 1 - (lightness - 0.5).abs();
      out = _libClampRgb([
        out[0] + 0.698 * 0.065 * s * weight,
        out[1] + 0.698 * 0.015 * s * weight,
        out[2] - 0.698 * 0.065 * s * weight,
      ]);
      final amp = (4 + 14 * s).round() / 255;
      final delta = grainRgbDelta(pixelX, pixelY, 7, amp);
      return _libClampRgb([for (var c = 0; c < 3; c++) out[c] + delta[c]]);
    case LibraryPreviewOpKind.sepia:
      return _libClampRgb([
        (1 - 0.607 * s) * rgb[0] + 0.769 * s * rgb[1] + 0.189 * s * rgb[2],
        0.349 * s * rgb[0] + (1 - 0.314 * s) * rgb[1] + 0.168 * s * rgb[2],
        0.272 * s * rgb[0] + 0.534 * s * rgb[1] + (1 - 0.869 * s) * rgb[2],
      ]);
    case LibraryPreviewOpKind.duotone:
      final grey = _libLuma(rgb);
      final tone = [
        24 / 255 + grey * 0.82,
        24 / 255 + grey * 0.79,
        28 / 255 + grey * 0.36,
      ];
      return [for (var c = 0; c < 3; c++) rgb[c] + (tone[c] - rgb[c]) * s];
    case LibraryPreviewOpKind.crossProcess:
      return [
        _libCurve(rgb[0], const [0, 0.5, 1], [0.08 * s, 0.55, 1 - 0.05 * s]),
        _libCurve(rgb[1], const [0, 0.5, 1], [0, 0.5 - 0.05 * s, 1]),
        _libCurve(
            rgb[2], const [0, 0.5, 1], [0.12 * s, 0.5 + 0.06 * s, 1 - 0.1 * s]),
      ];
    case LibraryPreviewOpKind.bwContrast:
      final mono = _libSaturation(rgb, 1 - s);
      return _libCurveAll(
        mono,
        const [0, 0.25, 0.75, 1],
        [0, 0.25 - 0.09 * s, 0.75 + 0.09 * s, 1],
      );
    default:
      return rgb;
  }
}

/// Applies a whole library stack to [centre], sampling raw
/// (pre-library) neighbours through [sampleRaw] at texel
/// offsets for the spatial op. Identical math to the shader
/// `applyLibrary` (base + whole-frame variants).
List<double> applyLibraryOps(
  List<LibraryPreviewOp> ops,
  List<double> centre, {
  required List<double> Function(int dx, int dy) sampleRaw,
  double frameU = 0.5,
  double frameV = 0.5,
  int pixelX = 0,
  int pixelY = 0,
  int frameWidthPx = 320,
  int frameHeightPx = 180,
}) {
  if (ops.isEmpty) return centre;
  List<double> prefixAt(int dx, int dy, int upto) {
    var rgb = sampleRaw(dx, dy);
    for (var i = 0; i < upto; i++) {
      if (!ops[i].kind.isSpatial) {
        rgb = applyLibraryPointOp(
          rgb,
          ops[i],
          frameU: frameU + dx / frameWidthPx,
          frameV: frameV + dy / frameHeightPx,
          pixelX: pixelX + dx,
          pixelY: pixelY + dy,
        );
      }
    }
    return rgb;
  }

  List<double> gaussianAt(double sigma, int upto) {
    if (sigma <= 0.01) return prefixAt(0, 0, upto);
    final sum = [0.0, 0.0, 0.0];
    var weightSum = 0.0;
    for (var j = -6; j <= 6; j++) {
      for (var i = -6; i <= 6; i++) {
        final w = math.exp(-(i * i + j * j) / 8);
        final tap = prefixAt(
            (i * sigma * 0.5).round(), (j * sigma * 0.5).round(), upto);
        for (var c = 0; c < 3; c++) {
          sum[c] += w * tap[c];
        }
        weightSum += w;
      }
    }
    return [for (var c = 0; c < 3; c++) sum[c] / weightSum];
  }

  // Sobel edge magnitude per channel over the prefix frame.
  List<double> edgeAt(int upto) {
    double lumaAt(int dx, int dy) => _libLuma(prefixAt(dx, dy, upto));
    final gx = (lumaAt(1, -1) + 2 * lumaAt(1, 0) + lumaAt(1, 1)) -
        (lumaAt(-1, -1) + 2 * lumaAt(-1, 0) + lumaAt(-1, 1));
    final gy = (lumaAt(-1, 1) + 2 * lumaAt(0, 1) + lumaAt(1, 1)) -
        (lumaAt(-1, -1) + 2 * lumaAt(0, -1) + lumaAt(1, -1));
    final mag = math.sqrt(gx * gx + gy * gy) / 4;
    final channels = [0.0, 0.0, 0.0];
    for (var c = 0; c < 3; c++) {
      double at(int dx, int dy) => prefixAt(dx, dy, upto)[c];
      final cx = (at(1, -1) + 2 * at(1, 0) + at(1, 1)) -
          (at(-1, -1) + 2 * at(-1, 0) + at(-1, 1));
      final cy = (at(-1, 1) + 2 * at(0, 1) + at(1, 1)) -
          (at(-1, -1) + 2 * at(0, -1) + at(1, -1));
      channels[c] = math.sqrt(cx * cx + cy * cy) / 4;
    }
    return [mag, ...channels];
  }

  // Export screen presets: blend=all_mode=screen with
  // all_opacity = 1 - effectShare on yuv420p; FFmpeg screens
  // each YUV plane and all_opacity scales the screened
  // result toward the original (measured slice H).
  List<double> screenBlend(List<double> base, List<double> fx, double opacity) {
    final a = _libToYuv(base);
    final b = _libToYuv(_libClampRgb(fx));
    return _libFromYuv([
      for (var c = 0; c < 3; c++)
        a[c] + ((1 - (1 - a[c]) * (1 - b[c])) - a[c]) * (1 - opacity),
    ]);
  }

  var rgb = centre;
  for (var index = 0; index < ops.length; index++) {
    final op = ops[index];
    final s = op.strength.clamp(0.0, 1.0).toDouble();
    if (!op.kind.isSpatial) {
      rgb = applyLibraryPointOp(rgb, op,
          frameU: frameU, frameV: frameV, pixelX: pixelX, pixelY: pixelY);
      continue;
    }
    final base = prefixAt(0, 0, index);
    switch (op.kind) {
      case LibraryPreviewOpKind.rgbSplit:
        final dx = (14 * s).round();
        rgb = [prefixAt(-dx, 0, index)[0], base[1], prefixAt(dx, 0, index)[2]];
      case LibraryPreviewOpKind.pixelate:
      case LibraryPreviewOpKind.halftone:
        // FFmpeg pixelize box-averages the block (slice H);
        // partial edge blocks average in-frame pixels only.
        final block =
            (op.kind == LibraryPreviewOpKind.pixelate ? 2 + 30 * s : 3 + 9 * s)
                .round();
        final originX = (pixelX ~/ block) * block;
        final originY = (pixelY ~/ block) * block;
        final cellSum = [0.0, 0.0, 0.0];
        var cellCount = 0;
        for (var j = 0; j < block; j++) {
          final y = originY + j;
          if (y >= frameHeightPx) break;
          for (var i = 0; i < block; i++) {
            final x = originX + i;
            if (x >= frameWidthPx) break;
            final tap = prefixAt(x - pixelX, y - pixelY, index);
            for (var c = 0; c < 3; c++) {
              cellSum[c] += tap[c];
            }
            cellCount++;
          }
        }
        final cell = [
          for (var c = 0; c < 3; c++) cellSum[c] / cellCount,
        ];
        if (op.kind == LibraryPreviewOpKind.pixelate) {
          rgb = cell;
          break;
        }
        final grey = _libLuma(cell);
        final v = _libCurve(
          grey,
          const [0, 0.45, 0.55, 1],
          [0, 0.45 - 0.2 * s, 0.55 + 0.2 * s, 1],
        );
        rgb = [v, v, v];
      case LibraryPreviewOpKind.sketch:
        final mag = edgeAt(index)[0];
        final low = 0.12 - 0.08 * s;
        final high = 0.35 - 0.2 * s;
        final t = ((mag - low) / (high - low)).clamp(0.0, 1.0);
        final edge = t * t * (3 - 2 * t);
        rgb = [1 - edge, 1 - edge, 1 - edge];
      case LibraryPreviewOpKind.neonEdges:
        final e = edgeAt(index);
        final low = 0.1 - 0.06 * s;
        final high = 0.3 - 0.18 * s;
        double gate(double mag) {
          final t = ((mag - low) / (high - low)).clamp(0.0, 1.0);
          return t * t * (3 - 2 * t);
        }

        rgb = _libClampRgb([
          gate(e[1]) * (1 + 0.6 * s),
          gate(e[2]) * (1 + 0.4 * s),
          gate(e[3]) * (1 + 0.8 * s),
        ]);
      case LibraryPreviewOpKind.sharpenPop:
        final blurred = gaussianAt(1, index);
        rgb = _libClampRgb([
          for (var c = 0; c < 3; c++)
            base[c] + (0.4 + 1.6 * s) * (base[c] - blurred[c]),
        ]);
      case LibraryPreviewOpKind.dreamGlow:
        final soft = op.param > 0.5;
        final blurred = gaussianAt(soft ? 3 + 12 * s : 4 + 16 * s, index);
        rgb =
            screenBlend(base, blurred, soft ? 0.2 + 0.5 * s : 0.25 + 0.55 * s);
      case LibraryPreviewOpKind.aura:
        final blurred =
            _libSaturation(gaussianAt(8 + 30 * s, index), 1 + 0.5 * s);
        rgb = screenBlend(base, blurred, 0.2 + 0.5 * s);
      case LibraryPreviewOpKind.outlineGlow:
        final mag = edgeAt(index)[0];
        final low = 0.1 - 0.06 * s;
        final high = 0.3 - 0.18 * s;
        final t = ((mag - low) / (high - low)).clamp(0.0, 1.0);
        final edge = t * t * (3 - 2 * t) * (1 + 0.8 * s);
        rgb = screenBlend(base, [edge, edge, edge], 0.35 + 0.6 * s);
      case LibraryPreviewOpKind.neonOutline:
        final mag = edgeAt(index)[0];
        final low = 0.1 - 0.06 * s;
        final high = 0.3 - 0.18 * s;
        final t = ((mag - low) / (high - low)).clamp(0.0, 1.0);
        final edge = t * t * (3 - 2 * t);
        rgb = screenBlend(
            base, [edge * 0.91, edge * 0.89, edge * 0.47], 0.4 + 0.6 * s);
      case LibraryPreviewOpKind.edgePop:
        final e = edgeAt(index);
        rgb = screenBlend(
            base, [e[1] * 1.5, e[2] * 1.5, e[3] * 1.5], 0.25 + 0.55 * s);
      case LibraryPreviewOpKind.rimLight:
        final e = edgeAt(index);
        rgb = screenBlend(
          base,
          [
            e[1] * (1 + 0.7 * s),
            e[2] * (1 + 0.25 * s),
            e[3] * (1 - 0.4 * s),
          ],
          0.3 + 0.6 * s,
        );
      case LibraryPreviewOpKind.contourLines:
        final mag = edgeAt(index)[0];
        final threshold = (90 - 60 * s) / 255;
        final line = mag > threshold ? 1.0 : 0.0;
        rgb = screenBlend(base, [line, line, line * 200 / 255], 0.35 + 0.6 * s);
      case LibraryPreviewOpKind.backdropBlur:
        final blurred = gaussianAt(4 + 16 * s, index);
        final dx = (frameU - 0.5) / 0.42;
        final dy = (frameV - 0.52) / 0.46;
        final mask = (1.6 - 2.2 * math.sqrt(dx * dx + dy * dy)).clamp(0.0, 1.0);
        final merged = _libMaskedMerge(blurred, base, mask.toDouble());
        final opacity = 0.35 + 0.65 * s;
        rgb = [
          for (var c = 0; c < 3; c++) base[c] + (merged[c] - base[c]) * opacity,
        ];
      case LibraryPreviewOpKind.chromaPop:
        var out = _libSaturation(base, 1 + 0.6 * s);
        out = _libCurveAll(out, const [0, 0.25, 0.75, 1],
            [0, 0.25 - 0.05 * s, 0.75 + 0.05 * s, 1]);
        final blurred = gaussianAt(1, index);
        final delta = 0.7 * s * (_libLuma(base) - _libLuma(blurred));
        rgb = _libClampRgb([for (var c = 0; c < 3; c++) out[c] + delta]);
      case LibraryPreviewOpKind.instantFrame:
        // Export pads white (thicker bottom) then scales back:
        // the picture occupies the inner rect below.
        final left = 0.06 * s / (1 + 0.12 * s);
        final right = (0.06 * s + 1) / (1 + 0.12 * s);
        final top = 0.05 * s / (1 + 0.22 * s);
        final bottom = (0.05 * s + 1) / (1 + 0.22 * s);
        if (frameU < left ||
            frameU > right ||
            frameV < top ||
            frameV > bottom) {
          rgb = const [1, 1, 1];
        } else {
          final srcU = (frameU - left) / (right - left);
          final srcV = (frameV - top) / (bottom - top);
          rgb = prefixAt(
            ((srcU - frameU) * frameWidthPx).round(),
            ((srcV - frameV) * frameHeightPx).round(),
            index,
          );
        }
      default:
        rgb = base;
    }
  }
  return rgb;
}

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
    this.rangeLibraryOps = const [],
  });

  /// Effect-range library stack carried by this pass
  /// (slice H).
  final List<LibraryPreviewOp> rangeLibraryOps;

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
      postSharpnessAmount != 0 ||
      rangeLibraryOps.isNotEmpty;

  /// Uniform floats in whole-frame shader declaration order:
  /// uSize(2) uControl(4) uPost(4) uDenoise(4)
  /// uLibraryControl(4) + 4 library ops x4 = 34. The
  /// engine overwrites uSize with the input size; the values
  /// here are the stage size for CPU/tests.
  /// uLibraryControl = (rangeCount, postSplit, 0, 0).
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
      (postLut?.size ?? bakedGradeLutSize).toDouble(),
      denoise.blend,
      denoise.rangeSigma,
      denoise.blend > 0 ? 1.0 : 0.0,
      0.0,
      rangeLibraryOps.length.toDouble(),
      (postLut?.split ?? false) ? 1.0 : 0.0,
      0.0,
      0.0,
      for (var i = 0; i < maxLibraryPreviewOps; i++)
        ...(i < rangeLibraryOps.length
            ? [
                rangeLibraryOps[i].kind.index.toDouble(),
                rangeLibraryOps[i].strength,
                rangeLibraryOps[i].param,
                0.0,
              ]
            : const [0.0, 0.0, 0.0, 0.0]),
    ];
  }
}

/// Total float uniforms the whole-frame shader declares.
const int wholeFrameUniformFloatCount = 34;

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

  /// Slice H: false disables the pl=1 grey-collapse branch
  /// (additive lightness restore + clamp instead), giving the
  /// smooth extension baked as the second lattice half.
  bool greyBranch = true,

  /// Receives the signed margin to the grey-collapse
  /// boundary (min channel distance inside 0..1 after the
  /// offsets; negative = collapsed) for the split bake.
  void Function(double margin)? onGreyMargin,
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
    if (onGreyMargin != null) {
      var margin = double.infinity;
      for (final c in out) {
        margin = math.min(margin, math.min(c, 1 - c));
      }
      onGreyMargin(margin);
    }
    // Measured FFmpeg 9.1 behaviour (slice F): with pl=1, if
    // any channel leaves 0..1 after the offsets, the result
    // collapses to grey at the original lightness (e.g.
    // (124,249,150) with a +0.04 green-highlight offset, and
    // (200,100,50) with rh=0.5, both export as flat grey;
    // just inside range the additive restore below applies).
    // Modelling the branch keeps preview = export at extreme
    // wheels/tint instead of showing colour export greys out.
    if (greyBranch && out.any((c) => c < 0 || c > 1)) {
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
  colour.ColourWheels wheels, {
  bool greyBranch = true,
  void Function(double margin)? onGreyMargin,
}) {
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
    greyBranch: greyBranch,
    onGreyMargin: onGreyMargin,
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

  /// Slice H: false = smooth extension without the
  /// colorbalance grey-collapse branch (two-lattice bake).
  bool greyBranch = true,
  void Function(double margin)? onGreyMargin,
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
      greyBranch: greyBranch,
      onGreyMargin: onGreyMargin,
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
    rgb = applyColourWheelsRgb(rgb[0], rgb[1], rgb[2], grade.wheels,
        greyBranch: greyBranch, onGreyMargin: onGreyMargin);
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

  // Staged-colour cache keyed by half-texel sample position:
  // spatial ops (blur/denoise/library) re-sample the same
  // texels many times per output pixel.
  final stagedCache = <(int, int), List<double>>{};
  List<double> stagedAt(
    double sampleU,
    double sampleV,
    double frameU,
    double frameV,
    int px,
    int py,
  ) {
    final cacheKey = (
      (sampleU * source.width * 2).round(),
      (sampleV * source.height * 2).round(),
    );
    final cached = stagedCache[cacheKey];
    if (cached != null) return cached;
    final texel = sampleBilinear(sampleU, sampleV);
    var fg = [texel[0], texel[1], texel[2]];
    // Slice H: when the pre group is baked, sample the
    // lattice exactly as the shader does (split-aware), so
    // the CPU reference and parity tool measure the real
    // preview path including lattice interpolation, not the
    // exact point math the shader cannot run.
    if (program.preLut != null) {
      final sampled = program.preLut!.sample(fg[0], fg[1], fg[2]);
      stagedCache[cacheKey] = sampled;
      return sampled;
    }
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
    stagedCache[cacheKey] = fg;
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
        // Slice H library stack over the staged frame
        // (neighbours are staged colour, as in the shader).
        if (program.libraryOps.isNotEmpty) {
          fg = applyLibraryOps(
            program.libraryOps,
            fg,
            sampleRaw: (dx, dy) => stagedAt(
              sampleU + dx / source.width,
              sampleV + dy / source.height,
              frameU,
              frameV,
              px + dx,
              py + dy,
            ),
            frameU: frameU,
            frameV: frameV,
            pixelX: (frameU * source.width).round(),
            pixelY: (frameV * source.height).round(),
            frameWidthPx: source.width,
            frameHeightPx: source.height,
          );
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
      if (!program.wholeFramePost && program.postLut != null) {
        // Baked post group sampled as the shader samples it
        // (slice H); stage loop below is for unbaked groups.
        seenPre = program.preStageCount;
        colour = program.postLut!.sample(colour[0], colour[1], colour[2]);
      }
      for (final stage in program.stages) {
        if (!program.wholeFramePost && program.postLut != null) break;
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

/// Cross-patch NLM denoise over staged neighbours, identical
/// math to the shader `bilateralStaged` (see
/// [denoiseModelFor]).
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
  List<double> at(int dx, int dy) => stagedAt(
        sampleU + dx * stepU,
        sampleV + dy * stepV,
        frameU,
        frameV,
        px,
        py,
      );
  final patchCentre = [centre, at(1, 0), at(-1, 0), at(0, 1), at(0, -1)];
  const patchOffsets = [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)];
  final sum = [0.0, 0.0, 0.0];
  var weightSum = 0.0;
  for (var j = -6; j <= 6; j++) {
    for (var i = -6; i <= 6; i++) {
      final tap = at(i, j);
      var distSq = 0.0;
      for (var k = 0; k < patchOffsets.length; k++) {
        final (ox, oy) = patchOffsets[k];
        final patchTap = k == 0 ? tap : at(i + ox, j + oy);
        for (var c = 0; c < 3; c++) {
          final d = patchTap[c] - patchCentre[k][c];
          distSq += d * d;
        }
      }
      distSq /= patchOffsets.length;
      final w = math.exp(-(i * i + j * j) / 72.0) *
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
/// math to [wholeFrameShaderSource]: range denoise (cross-patch NLM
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
        final patchCentre = [
          centre,
          texelAt(x + 1, y),
          texelAt(x - 1, y),
          texelAt(x, y + 1),
          texelAt(x, y - 1),
        ];
        const patchOffsets = [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)];
        final sum = [0.0, 0.0, 0.0];
        var weightSum = 0.0;
        for (var j = -6; j <= 6; j++) {
          for (var i = -6; i <= 6; i++) {
            final tap = texelAt(x + i, y + j);
            var distSq = 0.0;
            for (var k = 0; k < patchOffsets.length; k++) {
              final (ox, oy) = patchOffsets[k];
              final patchTap = k == 0 ? tap : texelAt(x + i + ox, y + j + oy);
              for (var c = 0; c < 3; c++) {
                final d = patchTap[c] - patchCentre[k][c];
                distSq += d * d;
              }
            }
            distSq /= patchOffsets.length;
            final w = math.exp(-(i * i + j * j) / 72.0) *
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
      // Slice H range library stack over the composited
      // stage (neighbours are stage pixels, as in the
      // whole-frame shader; applied after the post grade,
      // before post vignette/grain).
      if (program.rangeLibraryOps.isNotEmpty) {
        colour = applyLibraryOps(
          program.rangeLibraryOps,
          colour,
          sampleRaw: (dx, dy) => texelAt(x + dx, y + dy),
          frameU: (x + 0.5) / width,
          frameV: (y + 0.5) / height,
          pixelX: x,
          pixelY: y,
          frameWidthPx: width,
          frameHeightPx: height,
        );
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
    'uniform vec4 uLibraryControl;',
    'uniform vec4 uLibrary0;',
    'uniform vec4 uLibrary1;',
    'uniform vec4 uLibrary2;',
    'uniform vec4 uLibrary3;',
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
