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
