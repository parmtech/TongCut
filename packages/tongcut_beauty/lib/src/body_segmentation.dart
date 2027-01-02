/// Classic-CV body segmentation approximation (slice I,
/// blueprint 3.8). NO AI, NO model, NO network: a GrabCut-like
/// iterative colour/motion segmentation in pure Dart.
///
/// How it works, exactly:
/// 1. The frame (and any reference frames) is box-downsampled
///    to a bounded grid (default longest side 192) so the
///    per-frame cost is predictable on device.
/// 2. Seeds: the frame border is sure background; strong
///    background-model / frame-difference motion pixels and
///    the core of an optional subject seed ellipse (derived
///    from face landmarks by [bodySeedFromFaceBox], or given
///    by the caller) are sure foreground; pixels matching a
///    per-pixel median background model built from reference
///    frames are sure background.
/// 3. Iterated refinement (GrabCut-style, with iterated
///    conditional modes instead of an exact graph cut):
///    foreground/background colour models (smoothed 4-bit-per-
///    channel histograms + diagonal Gaussians) are re-estimated
///    from the current labelling, then each pixel's label is
///    re-chosen to minimise unary colour/motion/seed cost
///    plus a contrast-sensitive Potts smoothness term over
///    the 4-neighbourhood. Sure seeds never flip.
/// 4. Cleanup: keep the foreground component that overlaps
///    the seeds, fill holes, drop islands, feather the alpha.
///
/// Honest limits (labelled wherever this drives a user-visible
/// effect): this is NOT a body-understanding model. It finds
/// "the subject that differs from the background / moves /
/// sits in the seed region", so it degrades when clothing
/// matches the background colour, when the camera pans (the
/// whole frame "moves"), when several people overlap, or
/// when the subject touches the frame border. Confidence is
/// reported ([BodyMask.confidence]) and callers fail closed
/// or label the approximation instead of faking a cutout.
/// Real-footage / real-device quality is NOT RUN; proof is
/// the synthetic moving-subject fixture below (IoU measured
/// against exact ground truth in tests).
library;

import 'dart:math' as math;

import 'pipeline.dart' show RgbaImage;

/// Normalised subject seed ellipse (centre + radii, 0..1).
class BodySeed {
  const BodySeed({
    required this.centreX,
    required this.centreY,
    required this.radiusX,
    required this.radiusY,
  });

  final double centreX;
  final double centreY;
  final double radiusX;
  final double radiusY;

  /// Ellipse distance: <=1 inside, >1 outside.
  double distance(double nx, double ny) {
    final dx = (nx - centreX) / math.max(radiusX, 1e-6);
    final dy = (ny - centreY) / math.max(radiusY, 1e-6);
    return math.sqrt(dx * dx + dy * dy);
  }
}

/// Seed ellipse for the body under a detected face.
/// [faceLeft]/[faceTop]/[faceRight]/[faceBottom] are the
/// normalised face bounding box. The body axis is the face
/// centre; shoulders are ~2.2 face-widths, and the ellipse
/// runs from just above the chin to the frame bottom (or
/// [bottom], e.g. a mask/track estimate). This is a
/// landmark-guided prior, not a body-landmark model.
BodySeed bodySeedFromFaceBox({
  required double faceLeft,
  required double faceTop,
  required double faceRight,
  required double faceBottom,
  double bottom = 1.0,
}) {
  final faceW = math.max(faceRight - faceLeft, 0.02);
  final faceH = math.max(faceBottom - faceTop, 0.02);
  // Include the head: the mask is the whole subject.
  final top = math.max(0.0, faceTop - 0.22 * faceH);
  final clampedBottom = bottom.clamp(top + 0.05, 1.0).toDouble();
  return BodySeed(
    centreX: (faceLeft + faceRight) / 2,
    centreY: (top + clampedBottom) / 2,
    radiusX: (1.25 * faceW).clamp(0.05, 0.48).toDouble(),
    radiusY: math.max((clampedBottom - top) / 2, 0.05),
  );
}

/// Segmentation result: feathered alpha at the input frame's
/// resolution plus the evidence behind it.
class BodyMask {
  const BodyMask({
    required this.width,
    required this.height,
    required this.alpha,
    required this.coverage,
    required this.confidence,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.notes,
  });

  final int width;
  final int height;

  /// 0..255 per pixel, row-major, length width*height.
  final List<int> alpha;

  /// Fraction of pixels with alpha >= 128.
  final double coverage;

  /// 0..1 heuristic confidence from colour separation,
  /// coverage sanity, seed agreement and motion support.
  /// Below [bodyMaskUsableConfidence] callers must not
  /// present this as a body cutout.
  final double confidence;

  /// Normalised bounding box of alpha >= 128 (0,0,0,0 when
  /// empty).
  final double left;
  final double top;
  final double right;
  final double bottom;

  /// Honest labels (method, weak evidence, ...).
  final List<String> notes;

  bool get usable => confidence >= bodyMaskUsableConfidence && coverage > 0;
  double get centreX => (left + right) / 2;
  double get centreY => (top + bottom) / 2;

  int alphaAt(int x, int y) => alpha[y * width + x];
}

/// Below this, a mask is not presented as a body cutout.
const double bodyMaskUsableConfidence = 0.35;

/// The one honest label for user-visible copy.
const String bodySegmentationLabel =
    'Classic on-device segmentation (no body model): an '
    'approximation that works best when the subject differs '
    'from the background and the camera is still.';

class _Grid {
  _Grid(this.w, this.h, this.rgb);
  final int w;
  final int h;
  final List<double> rgb; // w*h*3, 0..255
}

_Grid _downsample(RgbaImage img, int gw, int gh) {
  // Centre-sample each grid cell (not box average): O(grid)
  // instead of O(frame), which matters at export sizes.
  // Frame/background/previous all use the same sampling, so
  // colour comparisons stay consistent; the mask is
  // feathered on upsample either way.
  final rgb = List<double>.filled(gw * gh * 3, 0);
  for (var gy = 0; gy < gh; gy++) {
    final sy = ((gy + 0.5) * img.height / gh).floor().clamp(0, img.height - 1);
    for (var gx = 0; gx < gw; gx++) {
      final sx = ((gx + 0.5) * img.width / gw).floor().clamp(0, img.width - 1);
      final si = (sy * img.width + sx) * 4;
      final o = (gy * gw + gx) * 3;
      rgb[o] = img.pixels[si].toDouble();
      rgb[o + 1] = img.pixels[si + 1].toDouble();
      rgb[o + 2] = img.pixels[si + 2].toDouble();
    }
  }
  return _Grid(gw, gh, rgb);
}

double _colourDist(List<double> rgb, int o, double r, double g, double b) {
  final dr = rgb[o] - r, dg = rgb[o + 1] - g, db = rgb[o + 2] - b;
  // Luma-weighted so chroma differences count, not only value.
  return math.sqrt(0.30 * dr * dr +
      0.59 * dg * dg +
      0.11 * db * db +
      0.35 * ((dr - dg) * (dr - dg) + (dg - db) * (dg - db)));
}

/// Segments the subject in [frame] with classic CV only.
///
/// [backgroundFrames] are other frames of the same shot
/// (subject elsewhere / absent): their per-pixel median is
/// the background model. [previousFrame] gives frame-
/// difference motion. [seed] is a subject prior ellipse
/// (e.g. from face landmarks). At least one of the three
/// should be supplied; with none, a centre prior is used
/// and confidence is capped low — labelled, never faked.
BodyMask segmentBodyClassicCv(
  RgbaImage frame, {
  List<RgbaImage> backgroundFrames = const [],
  RgbaImage? previousFrame,
  BodySeed? seed,
  int maxGridDimension = 192,
  int iterations = 4,
}) {
  final scale = math.min(
    1.0,
    maxGridDimension / math.max(frame.width, frame.height),
  );
  final gw = math.max(8, (frame.width * scale).round());
  final gh = math.max(8, (frame.height * scale).round());
  final grid = _downsample(frame, gw, gh);
  final n = gw * gh;

  // Background model: per-pixel median of reference frames.
  List<double>? bgRgb;
  if (backgroundFrames.isNotEmpty) {
    final refs = [for (final f in backgroundFrames) _downsample(f, gw, gh)];
    bgRgb = List<double>.filled(n * 3, 0);
    final column = List<double>.filled(refs.length, 0);
    for (var i = 0; i < n * 3; i++) {
      for (var k = 0; k < refs.length; k++) {
        column[k] = refs[k].rgb[i];
      }
      final sorted = List<double>.of(column)..sort();
      bgRgb[i] = sorted[sorted.length ~/ 2];
    }
  }
  final prev =
      previousFrame == null ? null : _downsample(previousFrame, gw, gh);

  final bgDist = List<double>.filled(n, -1);
  final motion = List<double>.filled(n, -1);
  for (var i = 0; i < n; i++) {
    final o = i * 3;
    if (bgRgb != null) {
      bgDist[i] =
          _colourDist(grid.rgb, o, bgRgb[o], bgRgb[o + 1], bgRgb[o + 2]);
    }
    if (prev != null) {
      motion[i] = _colourDist(
          grid.rgb, o, prev.rgb[o], prev.rgb[o + 1], prev.rgb[o + 2]);
    }
  }

  var effectiveSeed = seed ??
      const BodySeed(centreX: 0.5, centreY: 0.55, radiusX: 0.22, radiusY: 0.45);
  var autoSeed = false;
  if (seed == null && (bgRgb != null || prev != null)) {
    // No face seed: estimate one from the distribution of
    // changed pixels (background-model / motion). Weaker
    // than a face seed — confidence is capped below — but
    // far better than a blind centre prior for cutouts.
    final xs = <double>[];
    final ys = <double>[];
    for (var y = 0; y < gh; y++) {
      for (var x = 0; x < gw; x++) {
        final i = y * gw + x;
        if (bgDist[i] > 30 || motion[i] > 34) {
          xs.add((x + 0.5) / gw);
          ys.add((y + 0.5) / gh);
        }
      }
    }
    if (xs.length > n * 0.005 && xs.length < n * 0.6) {
      xs.sort();
      ys.sort();
      double pct(List<double> v, double q) => v[(q * (v.length - 1)).round()];
      final x0 = pct(xs, 0.04), x1 = pct(xs, 0.96);
      final y0 = pct(ys, 0.02), y1 = pct(ys, 0.98);
      effectiveSeed = BodySeed(
        centreX: (x0 + x1) / 2,
        centreY: (y0 + y1) / 2,
        radiusX: math.max((x1 - x0) / 2 * 1.18, 0.06),
        radiusY: math.max((y1 - y0) / 2 * 1.08, 0.08),
      );
      autoSeed = true;
    }
  }
  final hasSeed = seed != null || autoSeed;
  final hasEvidence =
      backgroundFrames.isNotEmpty || previousFrame != null || seed != null;

  // Seeds: -1 sure background, 1 sure foreground, 0 free.
  final sure = List<int>.filled(n, 0);
  final label = List<bool>.filled(n, false);
  final border = math.max(1, (math.min(gw, gh) * 0.02).round());
  var sureFg = 0;
  for (var y = 0; y < gh; y++) {
    for (var x = 0; x < gw; x++) {
      final i = y * gw + x;
      final nx = (x + 0.5) / gw;
      final ny = (y + 0.5) / gh;
      final seedD = effectiveSeed.distance(nx, ny);
      final strongChange =
          (bgDist[i] > 42) || (motion[i] > 42 && bgDist[i] != 0);
      if (x < border || y < border || x >= gw - border || y >= gh - border) {
        // Border is background unless the seed itself reaches
        // it (subject cropped by the frame edge).
        if (seedD > 0.85) sure[i] = -1;
      }
      // Inside the seed ellipse a background-model match
      // is NOT sure background: the median model is
      // contaminated wherever the subject sat in most
      // reference frames (slow-moving subject), and
      // locking those pixels out amputates limbs.
      if (bgRgb != null &&
          bgDist[i] >= 0 &&
          bgDist[i] < 9 &&
          (!hasSeed || seedD > 1.05)) {
        sure[i] = -1; // matches the background model
      }
      if (sure[i] == 0 && strongChange && seedD < 1.05) {
        sure[i] = 1;
      }
      if (sure[i] == 0 && hasSeed && seedD < 0.42) {
        sure[i] = 1; // seed core
      }
      if (sure[i] == 1) sureFg++;
      // Initial labelling: seed ellipse + changed pixels.
      // With a background model, unchanged pixels start as
      // background even inside the seed: otherwise the
      // foreground colour model learns wall/floor colours
      // from the seed ellipse and the mask leaks.
      label[i] = sure[i] == 1 ||
          (sure[i] == 0 &&
              seedD < 0.82 &&
              (bgDist[i] >= 0
                  ? (bgDist[i] > 14 || seedD < 0.55)
                  : (motion[i] >= 0
                      ? (motion[i] > 14 || seedD < 0.55)
                      : true)));
    }
  }
  if (sureFg == 0) {
    // No sure foreground: seed core becomes sure so the
    // colour model has something to learn from; confidence
    // will reflect the weak evidence.
    for (var y = 0; y < gh; y++) {
      for (var x = 0; x < gw; x++) {
        final i = y * gw + x;
        if (sure[i] == 0 &&
            effectiveSeed.distance((x + 0.5) / gw, (y + 0.5) / gh) < 0.4) {
          sure[i] = 1;
          label[i] = true;
          sureFg++;
        }
      }
    }
  }

  // Contrast-sensitive smoothness weights (right + down).
  double edgeWeight(int a, int b) {
    final d = _colourDist(grid.rgb, a * 3, grid.rgb[b * 3], grid.rgb[b * 3 + 1],
        grid.rgb[b * 3 + 2]);
    return math.exp(-(d * d) / (2 * 28 * 28));
  }

  final wRight = List<double>.filled(n, 0);
  final wDown = List<double>.filled(n, 0);
  for (var y = 0; y < gh; y++) {
    for (var x = 0; x < gw; x++) {
      final i = y * gw + x;
      if (x + 1 < gw) wRight[i] = edgeWeight(i, i + 1);
      if (y + 1 < gh) wDown[i] = edgeWeight(i, i + gw);
    }
  }

  var separation = 0.0;
  for (var round = 0; round < iterations; round++) {
    // --- Colour models from current labelling -------------
    const bins = 4096; // 4 bits/channel
    final histFg = List<double>.filled(bins, 0.5);
    final histBg = List<double>.filled(bins, 0.5);
    final meanFg = List<double>.filled(3, 0);
    final meanBg = List<double>.filled(3, 0);
    var countFg = 0.0, countBg = 0.0;
    int binOf(int i) {
      final o = i * 3;
      return ((grid.rgb[o] ~/ 16) << 8) |
          ((grid.rgb[o + 1] ~/ 16) << 4) |
          (grid.rgb[o + 2] ~/ 16);
    }

    for (var i = 0; i < n; i++) {
      final w = sure[i] != 0 ? 3.0 : 1.0;
      final o = i * 3;
      if (label[i]) {
        histFg[binOf(i)] += w;
        countFg += w;
        for (var c = 0; c < 3; c++) {
          meanFg[c] += grid.rgb[o + c] * w;
        }
      } else {
        histBg[binOf(i)] += w;
        countBg += w;
        for (var c = 0; c < 3; c++) {
          meanBg[c] += grid.rgb[o + c] * w;
        }
      }
    }
    if (countFg == 0 || countBg == 0) break;
    for (var c = 0; c < 3; c++) {
      meanFg[c] /= countFg;
      meanBg[c] /= countBg;
    }
    final varFg = List<double>.filled(3, 400);
    final varBg = List<double>.filled(3, 400);
    for (var i = 0; i < n; i++) {
      final o = i * 3;
      final mean = label[i] ? meanFg : meanBg;
      final variance = label[i] ? varFg : varBg;
      for (var c = 0; c < 3; c++) {
        final d = grid.rgb[o + c] - mean[c];
        variance[c] += d * d;
      }
    }
    for (var c = 0; c < 3; c++) {
      varFg[c] = math.max(varFg[c] / countFg, 120);
      varBg[c] = math.max(varBg[c] / countBg, 120);
    }
    // Per-bin log-likelihood tables (4096 bins): the
    // Gaussian term is evaluated at bin centres, so the
    // per-pixel unary cost is a table lookup instead of
    // six logarithms per pixel per round.
    List<double> logLikTable(bool fg) {
      final hist = fg ? histFg : histBg;
      final total = (fg ? countFg : countBg) + bins * 0.5;
      final mean = fg ? meanFg : meanBg;
      final variance = fg ? varFg : varBg;
      return List<double>.generate(bins, (bin) {
        final histLl = math.log(hist[bin] / total);
        final centre = [
          ((bin >> 8) & 0xF) * 16 + 8.0,
          ((bin >> 4) & 0xF) * 16 + 8.0,
          (bin & 0xF) * 16 + 8.0,
        ];
        var gaussLl = 0.0;
        for (var c = 0; c < 3; c++) {
          final d = centre[c] - mean[c];
          gaussLl += -0.5 *
              (math.log(2 * math.pi * variance[c]) + d * d / variance[c]);
        }
        return 0.72 * histLl + 0.28 * gaussLl;
      });
    }

    final llFgTable = logLikTable(true);
    final llBgTable = logLikTable(false);
    double logLik(int i, bool fg) => (fg ? llFgTable : llBgTable)[binOf(i)];

    // --- Unary costs ---------------------------------------
    final costFg = List<double>.filled(n, 0);
    final costBg = List<double>.filled(n, 0);
    var sepSum = 0.0;
    for (var y = 0; y < gh; y++) {
      for (var x = 0; x < gw; x++) {
        final i = y * gw + x;
        final llFg = logLik(i, true);
        final llBg = logLik(i, false);
        sepSum += (llFg - llBg).abs();
        var cf = -1.7 * llFg;
        var cb = -1.7 * llBg;
        final seedD = effectiveSeed.distance((x + 0.5) / gw, (y + 0.5) / gh);
        // Background-model / motion evidence.
        // A background model is direct evidence; frame
        // difference also lights the vacated ghost region,
        // so it is down-weighted when a model exists.
        final change =
            bgDist[i] >= 0 ? math.max(bgDist[i], motion[i] * 0.3) : motion[i];
        if (change >= 0) {
          var evidence = ((change - 16) / 40).clamp(-1.0, 1.5).toDouble();
          // Frame difference lights the vacated ghost too;
          // outside the seed ellipse it is weak evidence.
          if (hasSeed && bgDist[i] < 0 && seedD > 1.1) {
            evidence *= 0.2;
          }
          // Contaminated-median guard (see sure-seed note):
          // a background match inside the seed is weak
          // evidence against foreground.
          if (hasSeed && seedD < 1.0 && evidence < -0.15) {
            evidence = -0.15;
          }
          final weight = bgDist[i] >= 0 ? 2.6 : 1.5;
          cf -= weight * evidence;
          cb += weight * evidence;
        }
        // Seed prior: inside favours foreground, far outside
        // favours background (soft; colour can overrule).
        if (hasSeed || backgroundFrames.isEmpty) {
          final prior = ((1.15 - seedD) * 1.15).clamp(-2.6, 1.3).toDouble();
          cf -= prior;
          cb += prior;
        }
        costFg[i] = cf;
        costBg[i] = cb;
      }
    }
    separation = sepSum / n;

    // --- ICM sweeps (alternating direction) ----------------
    const lambda = 1.55;
    for (var sweep = 0; sweep < 3; sweep++) {
      final forward = sweep.isEven;
      for (var yi = 0; yi < gh; yi++) {
        final y = forward ? yi : gh - 1 - yi;
        for (var xi = 0; xi < gw; xi++) {
          final x = forward ? xi : gw - 1 - xi;
          final i = y * gw + x;
          if (sure[i] != 0) continue;
          var disagreeFg = 0.0; // cost of labelling fg
          var disagreeBg = 0.0;
          void neighbour(int j, double w) {
            if (label[j]) {
              disagreeBg += w;
            } else {
              disagreeFg += w;
            }
          }

          if (x > 0) neighbour(i - 1, wRight[i - 1]);
          if (x + 1 < gw) neighbour(i + 1, wRight[i]);
          if (y > 0) neighbour(i - gw, wDown[i - gw]);
          if (y + 1 < gh) neighbour(i + gw, wDown[i]);
          final eFg = costFg[i] + lambda * disagreeFg;
          final eBg = costBg[i] + lambda * disagreeBg;
          label[i] = eFg < eBg;
        }
      }
    }
  }

  // --- Cleanup: seeded component + hole fill ---------------
  final hint = List<bool>.filled(n, false);
  if (hasSeed) {
    for (var y = 0; y < gh; y++) {
      for (var x = 0; x < gw; x++) {
        hint[y * gw + x] =
            effectiveSeed.distance((x + 0.5) / gw, (y + 0.5) / gh) < 1.0;
      }
    }
  }
  final cleaned = _keepSeededComponent(label, sure, hint, gw, gh);
  _fillHoles(cleaned, gw, gh);

  // --- Feathered alpha at full resolution ------------------
  final alpha = List<int>.filled(frame.width * frame.height, 0);
  double sampleGrid(double nx, double ny) {
    final gx = (nx * gw - 0.5).clamp(0.0, gw - 1.0).toDouble();
    final gy = (ny * gh - 0.5).clamp(0.0, gh - 1.0).toDouble();
    final x0 = gx.floor(), y0 = gy.floor();
    final x1 = math.min(x0 + 1, gw - 1), y1 = math.min(y0 + 1, gh - 1);
    final tx = gx - x0, ty = gy - y0;
    double v(int x, int y) => cleaned[y * gw + x] ? 1.0 : 0.0;
    return (v(x0, y0) * (1 - tx) + v(x1, y0) * tx) * (1 - ty) +
        (v(x0, y1) * (1 - tx) + v(x1, y1) * tx) * ty;
  }

  var covered = 0;
  var minX = frame.width, minY = frame.height, maxX = -1, maxY = -1;
  for (var y = 0; y < frame.height; y++) {
    for (var x = 0; x < frame.width; x++) {
      final a =
          (sampleGrid((x + 0.5) / frame.width, (y + 0.5) / frame.height) * 255)
              .round()
              .clamp(0, 255);
      alpha[y * frame.width + x] = a;
      if (a >= 128) {
        covered++;
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
      }
    }
  }
  final coverage = covered / (frame.width * frame.height);

  // --- Confidence ------------------------------------------
  var seedAgree = 0, seedTotal = 0, motionSupport = 0, fgTotal = 0;
  for (var i = 0; i < n; i++) {
    if (sure[i] != 0) {
      seedTotal++;
      if (label[i] == (sure[i] == 1)) seedAgree++;
    }
    if (cleaned[i]) {
      fgTotal++;
      if (bgDist[i] > 24 || motion[i] > 24) motionSupport++;
    }
  }
  final sepScore = (separation / 3.2).clamp(0.0, 1.0).toDouble();
  final coverageScore = coverage <= 0.01 || coverage >= 0.9
      ? 0.0
      : coverage < 0.04
          ? coverage / 0.04
          : coverage > 0.75
              ? (0.9 - coverage) / 0.15
              : 1.0;
  final agreeScore = seedTotal == 0 ? 0.5 : seedAgree / seedTotal;
  final supportScore = fgTotal == 0
      ? 0.0
      : (backgroundFrames.isEmpty && previousFrame == null)
          ? 0.55 // colour/seed only: inherently weaker
          : (motionSupport / fgTotal).clamp(0.0, 1.0).toDouble();
  var confidence = 0.34 * sepScore +
      0.24 * coverageScore +
      0.18 * agreeScore +
      0.24 * supportScore;
  // Separation gate: on a near-uniform frame the seed
  // ellipse alone must not invent a subject — without
  // foreground/background colour separation there is no
  // segmentation, however tidy the coverage looks.
  confidence *= 0.2 + 0.8 * sepScore;
  confidence = math.min(confidence, 0.97);
  if (!hasEvidence) confidence = math.min(confidence, 0.3);
  // Evidence ceilings: seed-only colour segmentation is
  // inherently weaker than a background model, however
  // clean the colour separation looks.
  if (backgroundFrames.isEmpty && previousFrame == null && seed != null) {
    confidence = math.min(confidence, 0.75);
  } else if (backgroundFrames.isEmpty && previousFrame != null) {
    confidence = math.min(confidence, 0.86);
  }
  if (autoSeed) confidence = math.min(confidence, 0.92);
  confidence = confidence.clamp(0.0, 1.0).toDouble();

  final notes = <String>[
    bodySegmentationLabel,
    if (!hasEvidence)
      'No background reference, motion or face seed: centre '
          'prior only, confidence capped.',
    if (autoSeed)
      'Subject seed estimated from changed pixels (no face '
          'seed); confidence capped.',
    if (confidence < bodyMaskUsableConfidence)
      'Segmentation confidence is low '
          '(${(confidence * 100).round()}%); not presented as '
          'a body cutout.',
  ];

  return BodyMask(
    width: frame.width,
    height: frame.height,
    alpha: alpha,
    coverage: coverage,
    confidence: confidence,
    left: maxX < 0 ? 0 : minX / frame.width,
    top: maxY < 0 ? 0 : minY / frame.height,
    right: maxX < 0 ? 0 : (maxX + 1) / frame.width,
    bottom: maxY < 0 ? 0 : (maxY + 1) / frame.height,
    notes: notes,
  );
}

List<bool> _keepSeededComponent(
  List<bool> label,
  List<int> sure,
  List<bool> hint,
  int gw,
  int gh,
) {
  final component = List<int>.filled(gw * gh, -1);
  final sizes = <int>[];
  final seeded = <bool>[];
  final hinted = <bool>[];
  for (var start = 0; start < gw * gh; start++) {
    if (!label[start] || component[start] >= 0) continue;
    final id = sizes.length;
    var size = 0;
    var hasSeed = false;
    var hintCount = 0;
    final stack = [start];
    component[start] = id;
    while (stack.isNotEmpty) {
      final i = stack.removeLast();
      size++;
      if (sure[i] == 1) hasSeed = true;
      if (hint[i]) hintCount++;
      final x = i % gw, y = i ~/ gw;
      for (final j in [
        if (x > 0) i - 1,
        if (x + 1 < gw) i + 1,
        if (y > 0) i - gw,
        if (y + 1 < gh) i + gw,
      ]) {
        if (label[j] && component[j] < 0) {
          component[j] = id;
          stack.add(j);
        }
      }
    }
    sizes.add(size);
    seeded.add(hasSeed);
    hinted.add(size > 0 && hintCount / size > 0.6);
  }
  if (sizes.isEmpty) return List<bool>.filled(gw * gh, false);
  // Largest seeded component; else largest overall. Small
  // seeded fragments (a hand) join if >= 2% of the main one.
  var main = -1;
  for (var id = 0; id < sizes.length; id++) {
    if (seeded[id] && (main < 0 || sizes[id] > sizes[main])) main = id;
  }
  if (main < 0) {
    main = 0;
    for (var id = 1; id < sizes.length; id++) {
      if (sizes[id] > sizes[main]) main = id;
    }
  }
  return [
    for (var i = 0; i < gw * gh; i++)
      component[i] == main ||
          (component[i] >= 0 &&
              (seeded[component[i]] || hinted[component[i]]) &&
              sizes[component[i]] >= 0.015 * sizes[main]),
  ];
}

void _fillHoles(List<bool> mask, int gw, int gh) {
  final outside = List<bool>.filled(gw * gh, false);
  final stack = <int>[];
  for (var x = 0; x < gw; x++) {
    for (final i in [x, (gh - 1) * gw + x]) {
      if (!mask[i] && !outside[i]) {
        outside[i] = true;
        stack.add(i);
      }
    }
  }
  for (var y = 0; y < gh; y++) {
    for (final i in [y * gw, y * gw + gw - 1]) {
      if (!mask[i] && !outside[i]) {
        outside[i] = true;
        stack.add(i);
      }
    }
  }
  while (stack.isNotEmpty) {
    final i = stack.removeLast();
    final x = i % gw, y = i ~/ gw;
    for (final j in [
      if (x > 0) i - 1,
      if (x + 1 < gw) i + 1,
      if (y > 0) i - gw,
      if (y + 1 < gh) i + gw,
    ]) {
      if (!mask[j] && !outside[j]) {
        outside[j] = true;
        stack.add(j);
      }
    }
  }
  for (var i = 0; i < gw * gh; i++) {
    if (!outside[i]) mask[i] = true;
  }
}

/// Intersection-over-union of [mask] (alpha >= 128) against
/// a ground-truth alpha list of the same size. Test/harness
/// metric; 1.0 is a perfect cutout.
double bodyMaskIou(BodyMask mask, List<int> groundTruthAlpha) {
  var intersection = 0, union = 0;
  for (var i = 0; i < mask.alpha.length; i++) {
    final a = mask.alpha[i] >= 128;
    final b = groundTruthAlpha[i] >= 128;
    if (a && b) intersection++;
    if (a || b) union++;
  }
  return union == 0 ? 1.0 : intersection / union;
}

// ---------------------------------------------------------------------------
// Mask-driven body effects (3.8): the cutout actually drives
// looks, in the same Dart path preview/photo/export share.
// ---------------------------------------------------------------------------

enum BodyCutoutEffect {
  /// Background blurred, subject sharp.
  backdropBlur,

  /// Background desaturated/darkened, subject in colour.
  colourPop,

  /// Subject matte-lemon on carbon (own palette).
  silhouette,

  /// Warm rim glow along the mask edge over the frame.
  rimGlow,
}

/// Applies [effect] at [strength] 0..1 using [mask] (same
/// dimensions as [image]). Deterministic; alpha preserved.
RgbaImage applyBodyCutoutEffect(
  RgbaImage image,
  BodyMask mask,
  BodyCutoutEffect effect,
  double strength,
) {
  if (mask.width != image.width || mask.height != image.height) {
    throw ArgumentError('mask ${mask.width}x${mask.height} does not '
        'match image ${image.width}x${image.height}');
  }
  final s = strength.clamp(0.0, 1.0).toDouble();
  if (s == 0) return image.copy();
  final w = image.width, h = image.height;
  final out = image.copy();

  List<int> blurred(int radius) {
    // Separable sliding-window box blur, edge-clamped:
    // O(w*h) regardless of radius. Plain List<int> buffers:
    // this package's import allowlist is dart:math only
    // (structural no-network scan in test/run_tests.dart),
    // so no dart:typed_data here. Averages stay in 0..255,
    // so results are identical to the typed-buffer version.
    var src = List<int>.of(image.pixels);
    for (var pass = 0; pass < 2; pass++) {
      final dst = List<int>.of(src);
      final span = 2 * radius + 1;
      if (pass == 0) {
        for (var y = 0; y < h; y++) {
          var ar = 0, ag = 0, ab = 0;
          for (var d = -radius; d <= radius; d++) {
            final o = (y * w + d.clamp(0, w - 1)) * 4;
            ar += src[o];
            ag += src[o + 1];
            ab += src[o + 2];
          }
          for (var x = 0; x < w; x++) {
            final o = (y * w + x) * 4;
            dst[o] = ar ~/ span;
            dst[o + 1] = ag ~/ span;
            dst[o + 2] = ab ~/ span;
            final outO = (y * w + (x - radius).clamp(0, w - 1)) * 4;
            final inO = (y * w + (x + radius + 1).clamp(0, w - 1)) * 4;
            ar += src[inO] - src[outO];
            ag += src[inO + 1] - src[outO + 1];
            ab += src[inO + 2] - src[outO + 2];
          }
        }
      } else {
        for (var x = 0; x < w; x++) {
          var ar = 0, ag = 0, ab = 0;
          for (var d = -radius; d <= radius; d++) {
            final o = (d.clamp(0, h - 1) * w + x) * 4;
            ar += src[o];
            ag += src[o + 1];
            ab += src[o + 2];
          }
          for (var y = 0; y < h; y++) {
            final o = (y * w + x) * 4;
            dst[o] = ar ~/ span;
            dst[o + 1] = ag ~/ span;
            dst[o + 2] = ab ~/ span;
            final outO = ((y - radius).clamp(0, h - 1) * w + x) * 4;
            final inO = ((y + radius + 1).clamp(0, h - 1) * w + x) * 4;
            ar += src[inO] - src[outO];
            ag += src[inO + 1] - src[outO + 1];
            ab += src[inO + 2] - src[outO + 2];
          }
        }
      }
      src = dst;
    }
    return src;
  }

  final blurPx = effect == BodyCutoutEffect.backdropBlur
      ? blurred(math.max(2, (w * 0.02 * s).round()))
      : null;

  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      final o = i * 4;
      final m = mask.alpha[i] / 255.0;
      final r = image.pixels[o],
          g = image.pixels[o + 1],
          b = image.pixels[o + 2];
      switch (effect) {
        case BodyCutoutEffect.backdropBlur:
          final t = (1 - m) * s;
          out.pixels[o] = (r + (blurPx![o] - r) * t).round();
          out.pixels[o + 1] = (g + (blurPx[o + 1] - g) * t).round();
          out.pixels[o + 2] = (b + (blurPx[o + 2] - b) * t).round();
        case BodyCutoutEffect.colourPop:
          final grey = (0.2126 * r + 0.7152 * g + 0.0722 * b) * 0.72;
          final t = (1 - m) * s;
          out.pixels[o] = (r + (grey - r) * t).round();
          out.pixels[o + 1] = (g + (grey - g) * t).round();
          out.pixels[o + 2] = (b + (grey - b) * t).round();
        case BodyCutoutEffect.silhouette:
          // Carbon (24,24,28) background, matte lemon
          // (232,226,119) subject, feathered by mask alpha.
          const bg = [24, 24, 28];
          const fg = [232, 226, 119];
          for (var c = 0; c < 3; c++) {
            final target = bg[c] + (fg[c] - bg[c]) * m;
            final src = image.pixels[o + c];
            out.pixels[o + c] =
                (src + (target - src) * s).round().clamp(0, 255);
          }
        case BodyCutoutEffect.rimGlow:
          // Edge band: mask gradient magnitude.
          final mx = x + 1 < w ? mask.alpha[i + 1] : mask.alpha[i];
          final my = y + 1 < h ? mask.alpha[i + w] : mask.alpha[i];
          final edge =
              ((mx - mask.alpha[i]).abs() + (my - mask.alpha[i]).abs()) / 255.0;
          final glow = (edge * 2.2).clamp(0.0, 1.0) * s;
          out.pixels[o] = (r + (255 - r) * glow * 0.9).round();
          out.pixels[o + 1] = (g + (214 - g) * glow * 0.8).round();
          out.pixels[o + 2] = (b + (120 - b) * glow * 0.55).round();
      }
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// Synthetic moving-subject fixture (tests/harness only).
// A drawn person (head/hair/torso/arms/legs) translating
// across a static room; ground truth is the exact shape
// predicate. No real person's image; not a quality claim
// for real footage.
// ---------------------------------------------------------------------------

/// Subject centre-x for fixture time [t] in 0..1.
double syntheticSubjectCentreX(double t) => 0.34 + 0.32 * t.clamp(0.0, 1.0);

bool _syntheticSubjectContains(double nx, double ny, double cx) {
  bool ellipse(double ex, double ey, double rx, double ry) {
    final dx = (nx - ex) / rx, dy = (ny - ey) / ry;
    return dx * dx + dy * dy <= 1;
  }

  bool rect(double x0, double y0, double x1, double y1) =>
      nx >= x0 && nx <= x1 && ny >= y0 && ny <= y1;
  // Head + hair.
  if (ellipse(cx, 0.20, 0.055, 0.085)) return true;
  // Torso (shirt), slightly tapered: width shrinks downward.
  final torsoHalf = 0.085 - 0.025 * ((ny - 0.29) / 0.30).clamp(0.0, 1.0);
  if (ny >= 0.29 && ny <= 0.59 && (nx - cx).abs() <= torsoHalf) return true;
  // Arms angled down-out.
  for (final side in [-1.0, 1.0]) {
    final armCx = cx + side * (0.085 + 0.05 * ((ny - 0.31) / 0.28));
    if (ny >= 0.31 && ny <= 0.59 && (nx - armCx).abs() <= 0.022) return true;
  }
  // Legs (trousers) + shoes.
  for (final side in [-1.0, 1.0]) {
    if (rect(
        cx + side * 0.045 - 0.026, 0.59, cx + side * 0.045 + 0.026, 0.92)) {
      return true;
    }
    if (rect(
        cx + side * 0.045 - 0.034, 0.92, cx + side * 0.045 + 0.034, 0.955)) {
      return true;
    }
  }
  return false;
}

/// Ground-truth alpha (0/255) for the fixture at time [t].
List<int> syntheticSubjectGroundTruth({
  int width = 160,
  int height = 120,
  double t = 0.5,
}) {
  final cx = syntheticSubjectCentreX(t);
  return [
    for (var y = 0; y < height; y++)
      for (var x = 0; x < width; x++)
        _syntheticSubjectContains((x + 0.5) / width, (y + 0.5) / height, cx)
            ? 255
            : 0,
  ];
}

/// Fixture frame at time [t]: static room (gradient wall,
/// window, picture, floor, plant pot) + moving subject
/// (skin/hair/teal shirt/dark trousers) + small deterministic
/// texture noise so colour models cannot cheat on flat fills.
RgbaImage syntheticMovingSubjectFrame({
  int width = 160,
  int height = 120,
  double t = 0.5,
}) {
  final cx = syntheticSubjectCentreX(t);
  final px = List<int>.filled(width * height * 4, 255);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final nx = (x + 0.5) / width;
      final ny = (y + 0.5) / height;
      // Room.
      var r = 168 - (ny * 40).round();
      var g = 178 - (ny * 34).round();
      var b = 196 - (ny * 30).round();
      if (ny > 0.78) {
        r = 128;
        g = 102;
        b = 76; // floor
      }
      if (nx > 0.06 && nx < 0.24 && ny > 0.10 && ny < 0.46) {
        r = 214;
        g = 228;
        b = 238; // window
      }
      if (nx > 0.78 && nx < 0.93 && ny > 0.14 && ny < 0.40) {
        r = 146;
        g = 96;
        b = 84; // picture
      }
      if (nx > 0.86 && nx < 0.95 && ny > 0.62 && ny < 0.80) {
        r = 74;
        g = 118;
        b = 70; // plant
      }
      // Subject, painted by region.
      if (_syntheticSubjectContains(nx, ny, cx)) {
        final headD = math.sqrt(
            math.pow((nx - cx) / 0.055, 2) + math.pow((ny - 0.20) / 0.085, 2));
        if (headD <= 1) {
          if (ny < 0.165) {
            r = 52;
            g = 40;
            b = 34; // hair
          } else {
            r = 222;
            g = 184;
            b = 152; // skin
          }
        } else if (ny < 0.59) {
          r = 18;
          g = 128;
          b = 138; // teal shirt/arms
        } else if (ny < 0.92) {
          r = 44;
          g = 48;
          b = 72; // trousers
        } else {
          r = 30;
          g = 30;
          b = 34; // shoes
        }
      }
      final noise = ((x * 31 + y * 17) % 9) - 4;
      final o = (y * width + x) * 4;
      px[o] = (r + noise).clamp(0, 255);
      px[o + 1] = (g + noise).clamp(0, 255);
      px[o + 2] = (b + noise).clamp(0, 255);
      px[o + 3] = 255;
    }
  }
  return RgbaImage(width, height, px);
}
