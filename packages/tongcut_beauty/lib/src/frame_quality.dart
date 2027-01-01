/// Real-face path hardening (slice C, blueprint 4.2/4.3/4.4/4.5/8.9).
///
/// Pure-Dart guards between a detector's raw output and the beauty
/// passes, so real frames fail *labelled*, never silently distorted:
///
/// - [assessBeautyFrameQuality] classifies lighting (low-light /
///   overexposed / normal) from sampled luma, inside the face box
///   when a face is known. Low light is the common real-world cause
///   of missed/unstable landmarks; callers surface the label instead
///   of pretending the frame was fine.
/// - [selectBeautyFaces] sanitises detector output: low-confidence,
///   non-finite, degenerate/tiny and duplicate (high-IoU) faces are
///   dropped with counted reasons, survivors are ordered largest
///   first and capped, so a multi-face frame is deterministic and
///   bounded in cost (fps protection) instead of applying passes to
///   every spurious detection.
///
/// No model, no network, no synthetic landmarks: this only judges
/// frames/faces the platform detector actually returned. Real-face
/// accuracy on a physical device remains NOT RUN (owner device gate).
library;

import 'dart:math' as math;

import 'landmarks.dart';
import 'pipeline.dart' show RgbaImage, minFaceConfidence;

/// Lighting classification for one frame (or face region).
enum BeautyFrameLighting { normal, lowLight, overexposed }

/// Sampled luma statistics + classification for a frame/region.
class BeautyFrameQuality {
  const BeautyFrameQuality({
    required this.meanLuma,
    required this.darkFraction,
    required this.brightFraction,
    required this.lighting,
    required this.sampledPixels,
  });

  /// Mean Rec.601 luma, 0..1.
  final double meanLuma;

  /// Fraction of sampled pixels with luma < 0.12.
  final double darkFraction;

  /// Fraction of sampled pixels with luma > 0.95.
  final double brightFraction;

  final BeautyFrameLighting lighting;
  final int sampledPixels;

  bool get isLowLight => lighting == BeautyFrameLighting.lowLight;

  /// Honest user-facing label, or null when lighting is normal.
  String? get label => switch (lighting) {
    BeautyFrameLighting.normal => null,
    BeautyFrameLighting.lowLight =>
      'Low light in this frame: face detection and beauty may be '
          'less reliable. Brighter, even light works best.',
    BeautyFrameLighting.overexposed =>
      'This frame looks overexposed: beauty may look washed out '
          'on bright skin.',
  };
}

/// Thresholds are deliberately conservative: only clearly dark /
/// clearly blown frames are labelled, so normal footage is never
/// nagged. [face] restricts sampling to the face box (background
/// darkness alone does not make a well-lit face "low light").
BeautyFrameQuality assessBeautyFrameQuality(
  RgbaImage image, {
  FaceLandmarkSet? face,
}) {
  var x0 = 0, y0 = 0, x1 = image.width, y1 = image.height;
  if (face != null && face.points.isNotEmpty) {
    final b = face.boundingBox;
    x0 = (b.left.clamp(0.0, 1.0) * image.width).floor();
    y0 = (b.top.clamp(0.0, 1.0) * image.height).floor();
    x1 = (b.right.clamp(0.0, 1.0) * image.width).ceil();
    y1 = (b.bottom.clamp(0.0, 1.0) * image.height).ceil();
    if (x1 <= x0 || y1 <= y0) {
      x0 = 0;
      y0 = 0;
      x1 = image.width;
      y1 = image.height;
    }
  }
  // Bound the work: at most ~128x128 samples regardless of frame size.
  final stepX = math.max(1, (x1 - x0) ~/ 128);
  final stepY = math.max(1, (y1 - y0) ~/ 128);
  var sum = 0.0;
  var dark = 0, bright = 0, n = 0;
  for (var y = y0; y < y1; y += stepY) {
    for (var x = x0; x < x1; x += stepX) {
      final i = (y * image.width + x) * 4;
      final luma =
          (0.299 * image.pixels[i] +
              0.587 * image.pixels[i + 1] +
              0.114 * image.pixels[i + 2]) /
          255.0;
      sum += luma;
      if (luma < 0.12) dark++;
      if (luma > 0.95) bright++;
      n++;
    }
  }
  if (n == 0) {
    return const BeautyFrameQuality(
      meanLuma: 0,
      darkFraction: 0,
      brightFraction: 0,
      lighting: BeautyFrameLighting.normal,
      sampledPixels: 0,
    );
  }
  final mean = sum / n;
  final darkF = dark / n;
  final brightF = bright / n;
  final lighting = (mean < 0.18 || darkF > 0.60)
      ? BeautyFrameLighting.lowLight
      : (mean > 0.92 || brightF > 0.70)
      ? BeautyFrameLighting.overexposed
      : BeautyFrameLighting.normal;
  return BeautyFrameQuality(
    meanLuma: mean,
    darkFraction: darkF,
    brightFraction: brightF,
    lighting: lighting,
    sampledPixels: n,
  );
}

/// Intersection-over-union of two normalised boxes, 0..1.
double faceBoxIou(NormBox a, NormBox b) {
  final ix = math.max(
    0.0,
    math.min(a.right, b.right) - math.max(a.left, b.left),
  );
  final iy = math.max(
    0.0,
    math.min(a.bottom, b.bottom) - math.max(a.top, b.top),
  );
  final inter = ix * iy;
  final union = a.width * a.height + b.width * b.height - inter;
  if (union <= 0 || !union.isFinite) return 0;
  return inter / union;
}

/// Outcome of sanitising raw detector faces.
class BeautyFaceSelection {
  const BeautyFaceSelection({
    required this.selected,
    required this.skippedLowConfidence,
    required this.skippedInvalid,
    required this.skippedTiny,
    required this.skippedDuplicate,
    required this.skippedOverCap,
  });

  /// Faces beauty passes may run on, largest first.
  final List<FaceLandmarkSet> selected;
  final int skippedLowConfidence;

  /// Non-finite points/confidence or a degenerate/out-of-frame box.
  final int skippedInvalid;

  /// Box narrower than the minimum usable face width.
  final int skippedTiny;

  /// Near-duplicate of an already-selected face (IoU above threshold).
  final int skippedDuplicate;

  /// Usable but beyond the per-frame cap (cost/fps bound).
  final int skippedOverCap;

  int get skippedTotal =>
      skippedLowConfidence +
      skippedInvalid +
      skippedTiny +
      skippedDuplicate +
      skippedOverCap;

  /// Honest labels for anything skipped; empty when nothing was.
  List<String> get notes => [
    if (skippedDuplicate > 0)
      '$skippedDuplicate duplicate face detection(s) ignored.',
    if (skippedTiny > 0)
      '$skippedTiny face(s) too small in frame for beauty; skipped.',
    if (skippedInvalid > 0)
      '$skippedInvalid invalid face detection(s) ignored.',
    if (skippedOverCap > 0)
      'Beauty applied to the ${selected.length} largest faces; '
          '$skippedOverCap more face(s) skipped to keep preview '
          'responsive.',
  ];
}

/// Default per-frame face cap: matches the detector's maxFaces=4 and
/// bounds per-frame CPU cost on crowded frames.
const int kBeautyMaxFacesPerFrame = 4;

/// Minimum usable face width as a fraction of frame width. Below
/// this, landmark regions are a handful of pixels and makeup/reshape
/// would be noise, so the face is skipped and labelled.
const double kBeautyMinFaceWidth = 0.03;

/// Sanitises [faces] from any detector. Deterministic: equal inputs
/// give equal selection/order, which preview=export parity relies on.
BeautyFaceSelection selectBeautyFaces(
  List<FaceLandmarkSet> faces, {
  int maxFaces = kBeautyMaxFacesPerFrame,
  double minConfidence = minFaceConfidence,
  double minFaceWidth = kBeautyMinFaceWidth,
  double duplicateIou = 0.60,
}) {
  var lowConf = 0, invalid = 0, tiny = 0, duplicate = 0, overCap = 0;
  final usable = <FaceLandmarkSet>[];
  for (final face in faces) {
    if (!face.confidence.isFinite || face.confidence < minConfidence) {
      lowConf++;
      continue;
    }
    if (face.points.isEmpty || face.points.any((p) => !p.isFinite)) {
      invalid++;
      continue;
    }
    final b = face.boundingBox;
    if (!b.left.isFinite ||
        !b.top.isFinite ||
        !b.right.isFinite ||
        !b.bottom.isFinite ||
        b.width <= 0 ||
        b.height <= 0 ||
        b.right < 0 ||
        b.bottom < 0 ||
        b.left > 1 ||
        b.top > 1) {
      invalid++;
      continue;
    }
    if (b.width < minFaceWidth) {
      tiny++;
      continue;
    }
    usable.add(face);
  }
  // Largest first (area, then confidence): the subject faces win the
  // cap and duplicate resolution deterministically.
  usable.sort((a, b) {
    final areaA = a.boundingBox.width * a.boundingBox.height;
    final areaB = b.boundingBox.width * b.boundingBox.height;
    final byArea = areaB.compareTo(areaA);
    if (byArea != 0) return byArea;
    final byConf = b.confidence.compareTo(a.confidence);
    if (byConf != 0) return byConf;
    // Deterministic tie-break (Dart sort is not stable).
    final byX = a.boundingBox.centreX.compareTo(b.boundingBox.centreX);
    return byX != 0
        ? byX
        : a.boundingBox.centreY.compareTo(b.boundingBox.centreY);
  });
  final selected = <FaceLandmarkSet>[];
  for (final face in usable) {
    if (selected.any(
      (s) => faceBoxIou(s.boundingBox, face.boundingBox) > duplicateIou,
    )) {
      duplicate++;
      continue;
    }
    if (selected.length >= maxFaces) {
      overCap++;
      continue;
    }
    selected.add(face);
  }
  return BeautyFaceSelection(
    selected: List<FaceLandmarkSet>.unmodifiable(selected),
    skippedLowConfidence: lowConf,
    skippedInvalid: invalid,
    skippedTiny: tiny,
    skippedDuplicate: duplicate,
    skippedOverCap: overCap,
  );
}
