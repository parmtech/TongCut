#version 460 core
#include <flutter/runtime_effect.glsl>

// TongCut GPU beauty preview shader (slice C, blueprint 4.2/4.5).
// Own code; no third-party shader/assets. This is the *preview*
// approximation of the CPU reference pipeline
// (packages/tongcut_beauty pipeline.dart): skin smoothing is an
// edge-aware 8-tap blur inside the face ellipse, makeup tints are
// region-ellipse approximations (lips/blush), reshape is a gentle
// horizontal pinch. Export still uses the CPU reference per frame
// (beauty_export_prerender.dart), so preview is labelled an
// approximation and is NOT claimed pixel-identical to export.
// Uniform order is a contract with beauty_shader.dart
// (beautyShaderUniformValues); the drift test parses this file.

uniform vec2 uSize;        // frame size px
uniform vec4 uFaceBox;     // left, top, right, bottom (normalised)
uniform vec4 uControl;     // facePresent, beforeAfterMix, time, portraitLight
uniform vec4 uSkin;        // skinSmooth, blemish, darkCircle, teethWhitening
uniform vec4 uDetail;      // eyeBrightening, lipstick, blush, eyeshadow
uniform vec4 uMakeup;      // eyeliner, brows, lashes, contactLenses
uniform vec4 uReshape;     // faceSlim, jaw, cheek, chin (0..1)
uniform vec4 uLipColour;   // rgba 0..1 (a=0 => default tint)
uniform vec4 uBlushColour; // rgba 0..1 (a=0 => default tint)
uniform sampler2D uTex;

layout(location = 0) out vec4 fragColor;

float ellipseMask(vec2 uv, vec2 centre, vec2 radii) {
  vec2 d = (uv - centre) / max(radii, vec2(0.001));
  float r2 = dot(d, d);
  return smoothstep(1.0, 0.55, r2);
}

vec3 edgeAwareBlur(vec2 uv, vec3 centre, float radiusPx) {
  vec2 px = radiusPx / uSize;
  vec3 sum = centre;
  float wsum = 1.0;
  for (int i = 0; i < 8; i++) {
    float a = float(i) * 0.78539816339;
    vec2 off = vec2(cos(a), sin(a)) * px;
    vec3 s = texture(uTex, uv + off).rgb;
    // Range weight: preserve edges (eyes/lips/hairline).
    float diff = length(s - centre);
    float w = exp(-diff * diff * 18.0);
    sum += s * w;
    wsum += w;
  }
  return sum / wsum;
}

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  vec4 original = texture(uTex, uv);
  vec3 col = original.rgb;

  float facePresent = uControl.x;
  vec2 faceCentre = (uFaceBox.xy + uFaceBox.zw) * 0.5;
  vec2 faceRadii = max((uFaceBox.zw - uFaceBox.xy) * 0.5, vec2(0.01));
  float faceMask = facePresent * ellipseMask(uv, faceCentre, faceRadii * 1.05);

  // Reshape approximation: inverse-warp sample pulled toward the
  // face centre horizontally (slim) with jaw/cheek falloff.
  float slim = (uReshape.x * 0.10 + uReshape.y * 0.05 + uReshape.z * 0.04);
  if (facePresent > 0.5 && slim > 0.001) {
    vec2 warped = uv;
    float falloff = ellipseMask(uv, faceCentre, faceRadii);
    warped.x = faceCentre.x + (uv.x - faceCentre.x) * (1.0 + slim * falloff);
    col = texture(uTex, clamp(warped, vec2(0.0), vec2(1.0))).rgb;
  }

  // Skin: edge-aware smoothing + blemish (stronger blur) inside face.
  float smoothAmt = clamp(uSkin.x + uSkin.y * 0.6, 0.0, 1.0);
  if (smoothAmt > 0.001 && faceMask > 0.001) {
    vec3 blurred = edgeAwareBlur(uv, col, 2.0 + 4.0 * smoothAmt);
    col = mix(col, blurred, smoothAmt * 0.85 * faceMask);
  }
  // Gentle brightening: dark-circle / teeth / eye approximations are
  // region lifts, not landmark-precise (labelled preview approx).
  float lift = uSkin.z * 0.05 + uSkin.w * 0.03 + uDetail.x * 0.04;
  col += lift * faceMask;

  // Lipstick: lower-centre ellipse of the face box.
  if (uDetail.y > 0.001 && facePresent > 0.5) {
    vec2 lipCentre = faceCentre + vec2(0.0, faceRadii.y * 0.55);
    float m = ellipseMask(uv, lipCentre, faceRadii * vec2(0.42, 0.16));
    vec3 tint = uLipColour.a > 0.01 ? uLipColour.rgb : vec3(0.69, 0.19, 0.38);
    col = mix(col, tint, m * uDetail.y * 0.55);
  }
  // Blush: two cheek ellipses.
  if (uDetail.z > 0.001 && facePresent > 0.5) {
    vec3 tint = uBlushColour.a > 0.01 ? uBlushColour.rgb : vec3(0.90, 0.55, 0.50);
    float mL = ellipseMask(uv, faceCentre + vec2(-faceRadii.x * 0.55, faceRadii.y * 0.25),
                           faceRadii * vec2(0.38, 0.28));
    float mR = ellipseMask(uv, faceCentre + vec2(faceRadii.x * 0.55, faceRadii.y * 0.25),
                           faceRadii * vec2(0.38, 0.28));
    col = mix(col, tint, max(mL, mR) * uDetail.z * 0.35);
  }
  // Eyeshadow/eyeliner/brows/lashes/lenses: subtle upper-face tint
  // approximation (combined; CPU reference does the precise regions).
  float eyeAmt = clamp(uDetail.w + uMakeup.x + uMakeup.y + uMakeup.z + uMakeup.w,
                       0.0, 1.0);
  if (eyeAmt > 0.001 && facePresent > 0.5) {
    vec2 eyeCentre = faceCentre + vec2(0.0, -faceRadii.y * 0.28);
    float m = ellipseMask(uv, eyeCentre, faceRadii * vec2(0.75, 0.22));
    col = mix(col, col * 0.82, m * eyeAmt * 0.35);
  }

  // Portrait light: soft radial lift, frame-wide (matches CPU plan:
  // applies even with no face).
  if (uControl.w > 0.001) {
    float d = distance(uv, vec2(0.5, 0.42));
    col += uControl.w * 0.10 * smoothstep(0.85, 0.0, d);
  }

  col = clamp(col, 0.0, 1.0);
  // Before/after mix: 0 = original, 1 = edited.
  vec3 outRgb = mix(original.rgb, col, clamp(uControl.y, 0.0, 1.0));
  fragColor = vec4(outRgb, original.a);
}
