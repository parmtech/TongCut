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
