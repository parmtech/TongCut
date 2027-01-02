/// Beauty pipeline wiring (I4): landmark -> plan -> CPU reference / shader.
///
/// Deterministic classic image processing only: geometric warp from
/// landmarks, masked blur/blend, region tints, radial portrait light.
/// No AI generation, no model inference, no network. A real landmark
/// model is still NOT chosen (see `landmarks.dart`); until one is
/// reviewed for code+weights licence, the only provider here is
/// [SyntheticLandmarkProvider], which returns a parametric fixture face
/// for tests and preview plumbing — it does not detect anything.
///
/// [BeautyPipeline.applyCpu] is the reference implementation the GPU
/// passes ([beautyFragmentShader]) must match within tolerance; it runs
/// on plain RGBA byte lists so it is unit-testable anywhere. GPU
/// compile/run and real-time device performance are NOT RUN here.
library;

import 'dart:math' as math;

import 'beauty_params.dart';
import 'landmarks.dart';
import 'shader_uniforms.dart';

/// Minimum detector confidence for landmark-driven passes. Below this,
/// reshape/makeup/detail passes are dropped (fail closed: a wrong warp
/// is worse than no warp).
const double minFaceConfidence = 0.5;

// ---------------------------------------------------------------------------
// Synthetic fixture face + topology (tests / plumbing only, NOT a model)
// ---------------------------------------------------------------------------

/// Topology of the synthetic fixture. Indices are invented for the
/// fixture and must never be used with a real model's output.
LandmarkTopology syntheticTopology() {
  List<int> range(int start, int count) =>
      List<int>.generate(count, (i) => start + i);
  return LandmarkTopology(
    regions: <FaceRegion, List<int>>{
      FaceRegion.faceOval: range(100, 36),
      FaceRegion.leftEye: range(136, 12),
      FaceRegion.rightEye: range(148, 12),
      FaceRegion.leftBrow: range(160, 8),
      FaceRegion.rightBrow: range(168, 8),
      FaceRegion.nose: range(176, 10),
      FaceRegion.lipsOuter: range(186, 16),
      FaceRegion.lipsInner: range(202, 8),
      FaceRegion.leftCheek: range(210, 9),
      FaceRegion.rightCheek: range(219, 9),
      FaceRegion.jawline: range(228, 13),
      FaceRegion.forehead: range(241, 9),
    },
    anchors: <FaceAnchor, int>{
      FaceAnchor.noseTip: 0,
      FaceAnchor.noseBridge: 1,
      FaceAnchor.chinTip: 2,
      FaceAnchor.foreheadCentre: 3,
      FaceAnchor.leftEyeCentre: 4,
      FaceAnchor.rightEyeCentre: 5,
      FaceAnchor.leftMouthCorner: 6,
      FaceAnchor.rightMouthCorner: 7,
      FaceAnchor.upperLipCentre: 8,
      FaceAnchor.lowerLipCentre: 9,
      FaceAnchor.leftCheekbone: 10,
      FaceAnchor.rightCheekbone: 11,
      FaceAnchor.leftJawAngle: 12,
      FaceAnchor.rightJawAngle: 13,
    },
  );
}

/// Parametric synthetic face: ellipse head, symmetric features.
/// [cx]/[cy] centre, [rx]/[ry] radii in normalised coordinates.
FaceLandmarkSet syntheticFace({
  double cx = 0.5,
  double cy = 0.5,
  double rx = 0.28,
  double ry = 0.36,
  double confidence = 0.99,
  int? trackingId = 1,
}) {
  final pts = List<LandmarkPoint>.filled(
      faceLandmarkCount, const LandmarkPoint(0.5, 0.5));
  // Fill: golden-angle spiral inside the ellipse (deterministic).
  for (var i = 0; i < faceLandmarkCount; i++) {
    final t = (i + 0.5) / faceLandmarkCount;
    final r = math.sqrt(t);
    final a = i * 2.399963229728653;
    pts[i] = LandmarkPoint(
        cx + rx * r * math.cos(a), cy + ry * r * math.sin(a), -0.1 * r);
  }
  LandmarkPoint at(double dx, double dy) =>
      LandmarkPoint(cx + dx * rx, cy + dy * ry);
  void ring(int start, int count, double dx, double dy, double ex, double ey) {
    for (var i = 0; i < count; i++) {
      final a = 2 * math.pi * i / count;
      pts[start + i] = at(dx + ex * math.cos(a), dy + ey * math.sin(a));
    }
  }

  // Anchors.
  pts[0] = at(0, 0.18); // nose tip
  pts[1] = at(0, -0.12); // nose bridge
  pts[2] = at(0, 1.0); // chin
  pts[3] = at(0, -0.78); // forehead centre
  pts[4] = at(-0.38, -0.28); // left eye
  pts[5] = at(0.38, -0.28); // right eye
  pts[6] = at(-0.34, 0.55); // mouth corners
  pts[7] = at(0.34, 0.55);
  pts[8] = at(0, 0.47); // lips
  pts[9] = at(0, 0.63);
  pts[10] = at(-0.82, 0.08); // cheekbones
  pts[11] = at(0.82, 0.08);
  pts[12] = at(-0.72, 0.72); // jaw angles
  pts[13] = at(0.72, 0.72);
  // Regions (indices match syntheticTopology()).
  ring(100, 36, 0, 0, 1.0, 1.0); // face oval
  ring(136, 12, -0.38, -0.28, 0.20, 0.09); // eyes
  ring(148, 12, 0.38, -0.28, 0.20, 0.09);
  ring(160, 8, -0.38, -0.48, 0.24, 0.05); // brows
  ring(168, 8, 0.38, -0.48, 0.24, 0.05);
  ring(176, 10, 0, 0.05, 0.13, 0.30); // nose
  ring(186, 16, 0, 0.55, 0.34, 0.13); // lips outer
  ring(202, 8, 0, 0.55, 0.22, 0.05); // lips inner
  ring(210, 9, -0.55, 0.22, 0.26, 0.20); // cheeks
  ring(219, 9, 0.55, 0.22, 0.26, 0.20);
  for (var i = 0; i < 13; i++) {
    final a = math.pi * (0.08 + 0.84 * i / 12); // lower oval arc
    pts[228 + i] = at(math.cos(a), math.sin(a));
  }
  ring(241, 9, 0, -0.72, 0.55, 0.16); // forehead
  return FaceLandmarkSet(
      points: pts, confidence: confidence, trackingId: trackingId);
}

/// Test/plumbing provider: always returns the synthetic fixture.
/// NOT face detection; never ship as the production provider.
class SyntheticLandmarkProvider implements FaceLandmarkProvider {
  SyntheticLandmarkProvider({this.face});
  final FaceLandmarkSet? face;
  bool disposed = false;

  @override
  LandmarkTopology get topology => syntheticTopology();

  @override
  Future<List<FaceLandmarkSet>> detect(Object frameRef) async {
    if (disposed) throw StateError('provider disposed');
    return <FaceLandmarkSet>[face ?? syntheticFace()];
  }

  @override
  Future<void> dispose() async => disposed = true;
}

/// Temporal EMA smoothing of landmarks for video (jitter control).
/// Resets when the tracking id changes or confidence collapses.
class LandmarkSmoother {
  LandmarkSmoother({this.alpha = 0.45}) {
    if (alpha.isNaN || alpha <= 0 || alpha > 1) {
      throw ArgumentError.value(alpha, 'alpha', 'must be (0, 1]');
    }
  }
  final double alpha;
  FaceLandmarkSet? _prev;

  FaceLandmarkSet smooth(FaceLandmarkSet next) {
    final prev = _prev;
    if (prev == null ||
        prev.trackingId != next.trackingId ||
        next.confidence < minFaceConfidence) {
      _prev = next;
      return next;
    }
    final pts = <LandmarkPoint>[
      for (var i = 0; i < faceLandmarkCount; i++)
        LandmarkPoint(
          prev.points[i].x + (next.points[i].x - prev.points[i].x) * alpha,
          prev.points[i].y + (next.points[i].y - prev.points[i].y) * alpha,
          prev.points[i].z + (next.points[i].z - prev.points[i].z) * alpha,
        ),
    ];
    final out = FaceLandmarkSet(
        points: pts, confidence: next.confidence, trackingId: next.trackingId);
    _prev = out;
    return out;
  }

  void reset() => _prev = null;
}

// ---------------------------------------------------------------------------
// RGBA image + synthetic fixture image
// ---------------------------------------------------------------------------

/// Plain RGBA8 image, row-major, length `width * height * 4`.
class RgbaImage {
  RgbaImage(this.width, this.height, List<int> pixels)
      : pixels = List<int>.of(pixels) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('dimensions must be positive');
    }
    if (this.pixels.length != width * height * 4) {
      throw ArgumentError.value(this.pixels.length, 'pixels',
          'expected ${width * height * 4} bytes for ${width}x$height RGBA');
    }
    for (final v in this.pixels) {
      if (v < 0 || v > 255) throw ArgumentError('channel out of 0..255: $v');
    }
  }
  final int width;
  final int height;
  final List<int> pixels;

  RgbaImage copy() => RgbaImage(width, height, pixels);
  int channel(int x, int y, int c) => pixels[(y * width + x) * 4 + c];
}

/// Deterministic synthetic portrait matching [syntheticFace] geometry:
/// background gradient, skin ellipse, hair band, eyes, lips, teeth strip,
/// seeded blemish dots. Fixture only — no real person's image.
RgbaImage syntheticFaceImage({
  int width = 96,
  int height = 96,
  int seed = 7,
  double cx = 0.5,
  double cy = 0.5,
  double rx = 0.28,
  double ry = 0.36,
}) {
  final px = List<int>.filled(width * height * 4, 255);
  var state = seed & 0x7fffffff;
  int nextRand() {
    state = (state * 1103515245 + 12345) & 0x7fffffff;
    return state;
  }

  final blemishes = <(double, double)>[
    for (var i = 0; i < 26; i++)
      (
        cx + (nextRand() % 1000 / 1000 - 0.5) * 1.3 * rx,
        cy + (nextRand() % 1000 / 1000 - 0.35) * 1.1 * ry,
      ),
  ];
  bool inEllipse(
          double x, double y, double ex, double ey, double erx, double ery) =>
      ((x - ex) / erx) * ((x - ex) / erx) +
          ((y - ey) / ery) * ((y - ey) / ery) <=
      1;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final nx = (x + 0.5) / width;
      final ny = (y + 0.5) / height;
      var r = 96 + (ny * 60).round();
      var g = 116 + (ny * 50).round();
      var b = 140;
      if (inEllipse(nx, ny, cx, cy, rx, ry)) {
        r = 222;
        g = 184;
        b = 152;
        // Seeded skin texture so smoothing has variance to reduce.
        final tex = ((x * 31 + y * 17 + seed) % 13) - 6;
        r += tex;
        g += tex;
        b += tex;
        if (ny < cy - 0.62 * ry) {
          r = 62;
          g = 44;
          b = 34; // hair band
        }
        for (final side in <double>[-0.38, 0.38]) {
          if (inEllipse(
              nx, ny, cx + side * rx, cy - 0.28 * ry, 0.20 * rx, 0.09 * ry)) {
            r = 245;
            g = 245;
            b = 242; // eye white
          }
          if (inEllipse(
              nx, ny, cx + side * rx, cy - 0.28 * ry, 0.07 * rx, 0.07 * ry)) {
            r = 40;
            g = 30;
            b = 26; // iris
          }
          if (inEllipse(
              nx, ny, cx + side * rx, cy - 0.48 * ry, 0.24 * rx, 0.045 * ry)) {
            r = 70;
            g = 50;
            b = 38; // brow
          }
        }
        if (inEllipse(nx, ny, cx, cy + 0.55 * ry, 0.34 * rx, 0.13 * ry)) {
          r = 186;
          g = 96;
          b = 96; // lips
        }
        if (inEllipse(nx, ny, cx, cy + 0.55 * ry, 0.22 * rx, 0.045 * ry)) {
          r = 232;
          g = 224;
          b = 196; // teeth (slightly yellow)
        }
        for (final (bx, by) in blemishes) {
          if (inEllipse(nx, ny, bx, by, 0.016, 0.016)) {
            r = 150;
            g = 84;
            b = 70;
          }
        }
      }
      final o = (y * width + x) * 4;
      px[o] = r.clamp(0, 255);
      px[o + 1] = g.clamp(0, 255);
      px[o + 2] = b.clamp(0, 255);
      px[o + 3] = 255;
    }
  }
  return RgbaImage(width, height, px);
}

// ---------------------------------------------------------------------------
// Pipeline plan + CPU reference
// ---------------------------------------------------------------------------

/// Everything the platform layer needs for one frame.
class BeautyPipelinePlan {
  const BeautyPipelinePlan({
    required this.passes,
    required this.uniforms,
    required this.uniformBlockBytes,
    required this.landmarkTexture,
    required this.faceUsable,
    required this.notes,
  });

  /// Passes to run, in [BeautyPass] declaration order.
  final List<BeautyPass> passes;
  final List<ShaderUniform> uniforms;
  final int uniformBlockBytes;

  /// 468x1 RGBA float texels flattened (x,y,z,confidence) x 468,
  /// or empty when no usable face. Platform converts to its texture type.
  final List<double> landmarkTexture;
  final bool faceUsable;

  /// Human-readable reasons passes were dropped (honest UI/debug copy).
  final List<String> notes;
}

class BeautyPipeline {
  const BeautyPipeline();

  BeautyPipelinePlan plan(
    BeautySettings settings, {
    FaceLandmarkSet? face,
    double beforeAfterMix = 1.0,
    double timeSeconds = 0,
  }) {
    final usable = face != null && face.confidence >= minFaceConfidence;
    final notes = <String>[];
    var passes = activePasses(settings);
    if (!usable && settings.activeParameters.isNotEmpty) {
      // Landmark-driven passes fail closed; frame-wide portrait light
      // and composite may still run.
      final dropped = passes
          .where(
              (p) => p != BeautyPass.portraitLight && p != BeautyPass.composite)
          .toList();
      if (dropped.isNotEmpty) {
        notes.add(face == null
            ? 'no face detected: ${dropped.map((p) => p.name).join(', ')} skipped'
            : 'face confidence ${face.confidence} below '
                '$minFaceConfidence: ${dropped.map((p) => p.name).join(', ')} skipped');
      }
      passes = passes
          .where(
              (p) => p == BeautyPass.portraitLight || p == BeautyPass.composite)
          .toSet();
    }
    final uniforms = buildBeautyUniforms(settings,
        face: usable ? face : null,
        beforeAfterMix: beforeAfterMix,
        timeSeconds: timeSeconds);
    return BeautyPipelinePlan(
      passes: BeautyPass.values.where(passes.contains).toList(),
      uniforms: uniforms,
      uniformBlockBytes: uniformBlockLayout(uniforms).totalBytes,
      landmarkTexture: usable
          ? <double>[
              for (final p in face.points) ...<double>[
                p.x,
                p.y,
                p.z,
                face.confidence,
              ],
            ]
          : const <double>[],
      faceUsable: usable,
      notes: notes,
    );
  }

  /// CPU reference render. Covers warp (face/jaw/cheek slim), skin
  /// smooth/blemish/dark-circle, teeth/eye brighten, lipstick, blush,
  /// eyeshadow, hair tint, portrait light, before/after mix. Body
  /// reshape is rendered by applyBodyReshape in the frame applier
  /// (classic segmentation, slice I), not here; remaining makeup
  /// detail is a no-op here (documented, not faked).
  RgbaImage applyCpu(
    RgbaImage image,
    BeautySettings settings, {
    FaceLandmarkSet? face,
    LandmarkTopology? topology,
    double beforeAfterMix = 1.0,
  }) {
    if (beforeAfterMix.isNaN || beforeAfterMix < 0 || beforeAfterMix > 1) {
      throw ArgumentError.value(
          beforeAfterMix, 'beforeAfterMix', 'must be 0.0..1.0');
    }
    if (settings.isIdentity || beforeAfterMix == 0) return image.copy();
    final usable = face != null && face.confidence >= minFaceConfidence;
    var work = image.copy();
    if (usable) {
      work = _warp(work, settings, face);
      work = _skinAndDetail(work, settings, face, topology);
      work = _makeupAndHair(work, settings, face);
    }
    work = _portraitLight(work, settings, usable ? face : null);
    if (beforeAfterMix >= 1) return work;
    final out = image.copy();
    for (var i = 0; i < out.pixels.length; i++) {
      if (i % 4 == 3) continue; // alpha untouched
      out.pixels[i] = (image.pixels[i] +
              (work.pixels[i] - image.pixels[i]) * beforeAfterMix)
          .round()
          .clamp(0, 255);
    }
    return out;
  }

  double _mask(
      double nx, double ny, double cx, double cy, double rx, double ry) {
    if (rx <= 0 || ry <= 0) return 0;
    final d = math.sqrt(((nx - cx) / rx) * ((nx - cx) / rx) +
        ((ny - cy) / ry) * ((ny - cy) / ry));
    if (d >= 1) return 0;
    final t = 1 - d;
    return t * t * (3 - 2 * t); // smoothstep edge
  }

  RgbaImage _warp(RgbaImage img, BeautySettings s, FaceLandmarkSet face) {
    final slim = s.normalised(BeautyParameter.faceSlim);
    final jaw = s.normalised(BeautyParameter.jawReshape);
    final cheek = s.normalised(BeautyParameter.cheekReshape);
    if (slim == 0 && jaw == 0 && cheek == 0) return img;
    final box = face.boundingBox;
    final cx = box.centreX;
    final out = img.copy();
    double gauss(double v, double centre, double sigma) {
      final d = (v - centre) / sigma;
      return math.exp(-d * d);
    }

    for (var y = 0; y < img.height; y++) {
      final ny = (y + 0.5) / img.height;
      // Vertical weight bands: cheeks mid-face, jaw lower-face.
      final wCheek = gauss(ny, box.top + box.height * 0.58, box.height * 0.22);
      final wJaw = gauss(ny, box.top + box.height * 0.86, box.height * 0.16);
      final pull = 0.16 * slim * math.max(wCheek, wJaw) +
          0.12 * cheek * wCheek +
          0.14 * jaw * wJaw;
      if (pull == 0) continue;
      for (var x = 0; x < img.width; x++) {
        final nx = (x + 0.5) / img.width;
        // Inverse map: sample further from centre than output pixel,
        // so the face appears narrower. Outside face box: untouched.
        if (nx < box.left || nx > box.right) continue;
        final sx = cx + (nx - cx) * (1 + pull);
        final fx = (sx * img.width - 0.5).clamp(0.0, img.width - 1.0);
        final x0 = fx.floor();
        final x1 = math.min(x0 + 1, img.width - 1);
        final t = fx - x0;
        for (var c = 0; c < 3; c++) {
          final a = img.channel(x0, y, c);
          final b = img.channel(x1, y, c);
          out.pixels[(y * img.width + x) * 4 + c] =
              (a + (b - a) * t).round().clamp(0, 255);
        }
      }
    }
    return out;
  }

  RgbaImage _skinAndDetail(RgbaImage img, BeautySettings s,
      FaceLandmarkSet face, LandmarkTopology? topology) {
    final smooth = s.normalised(BeautyParameter.skinSmooth);
    final blemish = s.normalised(BeautyParameter.blemishRemoval);
    final dark = s.normalised(BeautyParameter.darkCircleReduction);
    final teeth = s.normalised(BeautyParameter.teethWhitening);
    final eyes = s.normalised(BeautyParameter.eyeBrightening);
    if (smooth == 0 && blemish == 0 && dark == 0 && teeth == 0 && eyes == 0) {
      return img;
    }
    final box = face.boundingBox;
    final cx = box.centreX;
    final cy = box.centreY;
    final rx = box.width / 2;
    final ry = box.height / 2;
    final out = img.copy();
    // Region centres from topology when configured, else face-box ratios
    // (synthetic fixture geometry). Real model must supply topology.
    (double, double) anchorOr(FaceAnchor a, double dx, double dy) {
      if (topology != null && topology.isConfigured) {
        final p = face.anchor(a, topology);
        return (p.x, p.y);
      }
      return (cx + dx * rx, cy + dy * ry);
    }

    final leftEye = anchorOr(FaceAnchor.leftEyeCentre, -0.38, -0.28);
    final rightEye = anchorOr(FaceAnchor.rightEyeCentre, 0.38, -0.28);
    final mouth = anchorOr(FaceAnchor.upperLipCentre, 0, 0.47);
    for (var y = 0; y < img.height; y++) {
      for (var x = 0; x < img.width; x++) {
        final nx = (x + 0.5) / img.width;
        final ny = (y + 0.5) / img.height;
        final faceMask = _mask(nx, ny, cx, cy, rx, ry);
        if (faceMask == 0) continue;
        // 3x3 box blur of source.
        final blur = <double>[0, 0, 0];
        var n = 0;
        for (var dy = -1; dy <= 1; dy++) {
          for (var dx = -1; dx <= 1; dx++) {
            final sx = (x + dx).clamp(0, img.width - 1);
            final sy = (y + dy).clamp(0, img.height - 1);
            for (var c = 0; c < 3; c++) {
              blur[c] += img.channel(sx, sy, c);
            }
            n++;
          }
        }
        for (var c = 0; c < 3; c++) {
          blur[c] /= n;
        }
        final o = (y * img.width + x) * 4;
        for (var c = 0; c < 3; c++) {
          var v = img.pixels[o + c].toDouble();
          final diff = (v - blur[c]).abs();
          // Edge guard: strong edges (eyes/lips/hairline) barely move.
          final edge = diff > 48 ? 0.15 : 1.0;
          var blend = smooth * 0.85 * faceMask * edge;
          if (diff > 18)
            blend = math.max(blend, blemish * 0.9 * faceMask * edge);
          v = v + (blur[c] - v) * blend.clamp(0.0, 1.0);
          out.pixels[o + c] = v.round().clamp(0, 255);
        }
        // Dark circles: gentle lift under each eye.
        if (dark > 0) {
          for (final eye in <(double, double)>[leftEye, rightEye]) {
            final m =
                _mask(nx, ny, eye.$1, eye.$2 + 0.16 * ry, 0.24 * rx, 0.13 * ry);
            if (m > 0) _lift(out, o, dark * 26 * m);
          }
        }
        // Eye brightening inside eye ellipses.
        if (eyes > 0) {
          for (final eye in <(double, double)>[leftEye, rightEye]) {
            final m = _mask(nx, ny, eye.$1, eye.$2, 0.22 * rx, 0.11 * ry);
            if (m > 0) _lift(out, o, eyes * 30 * m);
          }
        }
        // Teeth: brighten + desaturate yellow inside inner-lips band.
        if (teeth > 0) {
          final m = _mask(
              nx, ny, mouth.$1, mouth.$2 + 0.08 * ry, 0.24 * rx, 0.07 * ry);
          if (m > 0) {
            final grey =
                (out.pixels[o] + out.pixels[o + 1] + out.pixels[o + 2]) / 3;
            for (var c = 0; c < 3; c++) {
              final v = out.pixels[o + c];
              out.pixels[o + c] =
                  (v + (grey + 34 - v) * teeth * m).round().clamp(0, 255);
            }
          }
        }
      }
    }
    return out;
  }

  void _lift(RgbaImage img, int o, double amount) {
    for (var c = 0; c < 3; c++) {
      img.pixels[o + c] = (img.pixels[o + c] + amount).round().clamp(0, 255);
    }
  }

  void _tint(RgbaImage img, int o, RgbaColor colour, double amount) {
    final target = <int>[colour.r, colour.g, colour.b];
    for (var c = 0; c < 3; c++) {
      final v = img.pixels[o + c];
      img.pixels[o + c] =
          (v + (target[c] - v) * amount.clamp(0.0, 1.0)).round().clamp(0, 255);
    }
  }

  RgbaImage _makeupAndHair(
      RgbaImage img, BeautySettings s, FaceLandmarkSet face) {
    final lip = s.normalised(BeautyParameter.lipstick);
    final blush = s.normalised(BeautyParameter.blush);
    final shadow = s.normalised(BeautyParameter.eyeshadow);
    final hair = s.normalised(BeautyParameter.hairColour);
    if (lip == 0 && blush == 0 && shadow == 0 && hair == 0) return img;
    final box = face.boundingBox;
    final cx = box.centreX;
    final cy = box.centreY;
    final rx = box.width / 2;
    final ry = box.height / 2;
    final lipColour =
        s.colourOf(BeautyColourSlot.lipstick) ?? const RgbaColor(198, 40, 64);
    final blushColour =
        s.colourOf(BeautyColourSlot.blush) ?? const RgbaColor(232, 130, 130);
    final shadowColour =
        s.colourOf(BeautyColourSlot.eyeshadow) ?? const RgbaColor(120, 90, 160);
    final hairColour =
        s.colourOf(BeautyColourSlot.hair) ?? const RgbaColor(90, 50, 30);
    final out = img.copy();
    for (var y = 0; y < img.height; y++) {
      for (var x = 0; x < img.width; x++) {
        final nx = (x + 0.5) / img.width;
        final ny = (y + 0.5) / img.height;
        final o = (y * img.width + x) * 4;
        if (lip > 0) {
          final m = _mask(nx, ny, cx, cy + 0.55 * ry, 0.34 * rx, 0.13 * ry);
          if (m > 0) _tint(out, o, lipColour, lip * 0.8 * m);
        }
        if (blush > 0) {
          for (final side in <double>[-0.55, 0.55]) {
            final m = _mask(
                nx, ny, cx + side * rx, cy + 0.22 * ry, 0.30 * rx, 0.22 * ry);
            if (m > 0) _tint(out, o, blushColour, blush * 0.45 * m);
          }
        }
        if (shadow > 0) {
          for (final side in <double>[-0.38, 0.38]) {
            final m = _mask(
                nx, ny, cx + side * rx, cy - 0.40 * ry, 0.24 * rx, 0.10 * ry);
            if (m > 0) _tint(out, o, shadowColour, shadow * 0.5 * m);
          }
        }
        if (hair > 0 && ny < cy - 0.58 * ry) {
          final m = _mask(nx, ny, cx, cy, rx * 1.05, ry * 1.02);
          if (m > 0) _tint(out, o, hairColour, hair * 0.7 * m);
        }
      }
    }
    return out;
  }

  RgbaImage _portraitLight(
      RgbaImage img, BeautySettings s, FaceLandmarkSet? face) {
    final strength = s.normalised(BeautyParameter.portraitLight);
    if (strength == 0) return img;
    final cx = face?.boundingBox.centreX ?? 0.5;
    final cy = face?.boundingBox.centreY ?? 0.45;
    final out = img.copy();
    for (var y = 0; y < img.height; y++) {
      for (var x = 0; x < img.width; x++) {
        final nx = (x + 0.5) / img.width;
        final ny = (y + 0.5) / img.height;
        final d = math.sqrt((nx - cx) * (nx - cx) + (ny - cy) * (ny - cy));
        final glow = math.max(0.0, 1 - d / 0.75);
        _lift(out, (y * img.width + x) * 4, strength * 42 * glow * glow);
      }
    }
    return out;
  }
}

// ---------------------------------------------------------------------------
// GPU shader sources (contract-checked by tests; compile/run NOT RUN here)
// ---------------------------------------------------------------------------

/// Full-screen triangle vertex shader (GLSL ES 3.00).
const String beautyVertexShader = '''
#version 300 es
layout(location = 0) in vec2 aPos;
out vec2 vUv;
void main() {
  vUv = aPos * 0.5 + 0.5;
  gl_Position = vec4(aPos, 0.0, 1.0);
}
''';

/// Fragment shader implementing the same deterministic math as the CPU
/// reference for warp + skin blend + portrait light + composite, reading
/// exactly the uniforms from `buildBeautyUniforms`. Generated so uniform
/// names cannot drift from the Dart contract. Makeup/hair region passes
/// sample `uLandmarks` in the platform layer; their strengths/colours are
/// declared here so one program can host every pass.
String beautyFragmentShader() {
  final decls = StringBuffer();
  for (final p in BeautyParameter.values) {
    decls.writeln('uniform float ${strengthUniformName(p)};');
  }
  for (final slot in BeautyColourSlot.values) {
    decls.writeln('uniform vec4 ${colourUniformName(slot)};');
  }
  return '''
#version 300 es
precision highp float;
in vec2 vUv;
out vec4 fragColor;
uniform sampler2D uImage;
uniform sampler2D uLandmarks;
$decls
uniform int uPortraitLightStyle;
uniform int uBlushStyle;
uniform int uLensStyle;
uniform bool uFacePresent;
uniform float uFaceConfidence;
uniform vec4 uFaceBox;
uniform float uBeforeAfterMix;
uniform float uTimeSeconds;
uniform vec2 uTexelSize;

float gauss(float v, float centre, float sigma) {
  float d = (v - centre) / sigma;
  return exp(-d * d);
}
float ellipseMask(vec2 uv, vec2 c, vec2 r) {
  float d = length((uv - c) / r);
  return smoothstep(1.0, 0.55, d);
}
void main() {
  vec2 uv = vUv;
  vec4 original = texture(uImage, uv);
  vec2 centre = (uFaceBox.xy + uFaceBox.zw) * 0.5;
  vec2 halfSize = max((uFaceBox.zw - uFaceBox.xy) * 0.5, vec2(1e-4));
  if (uFacePresent && uv.x > uFaceBox.x && uv.x < uFaceBox.z) {
    float wCheek = gauss(uv.y, uFaceBox.y + halfSize.y * 1.16, halfSize.y * 0.44);
    float wJaw = gauss(uv.y, uFaceBox.y + halfSize.y * 1.72, halfSize.y * 0.32);
    float pull = 0.16 * uFaceSlim * max(wCheek, wJaw)
               + 0.12 * uCheekReshape * wCheek
               + 0.14 * uJawReshape * wJaw;
    uv.x = centre.x + (uv.x - centre.x) * (1.0 + pull);
  }
  vec3 col = texture(uImage, uv).rgb;
  if (uFacePresent && uSkinSmooth > 0.0) {
    vec3 blur = vec3(0.0);
    for (int dy = -1; dy <= 1; dy++) {
      for (int dx = -1; dx <= 1; dx++) {
        blur += texture(uImage, uv + vec2(float(dx), float(dy)) * uTexelSize * 2.0).rgb;
      }
    }
    blur /= 9.0;
    float mask = ellipseMask(vUv, centre, halfSize);
    float edge = length(col - blur) > 0.19 ? 0.15 : 1.0;
    float blend = clamp(uSkinSmooth * 0.85 * mask * edge, 0.0, 1.0);
    col = mix(col, blur, blend);
  }
  float glow = max(0.0, 1.0 - distance(vUv, centre) / 0.75);
  col += uPortraitLight * 0.165 * glow * glow;
  vec3 mixed = mix(original.rgb, col, uBeforeAfterMix);
  fragColor = vec4(mixed, original.a);
}
''';
}
