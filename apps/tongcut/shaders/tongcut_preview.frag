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
