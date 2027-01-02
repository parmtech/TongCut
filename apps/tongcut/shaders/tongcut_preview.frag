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
