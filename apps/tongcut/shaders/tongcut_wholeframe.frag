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
