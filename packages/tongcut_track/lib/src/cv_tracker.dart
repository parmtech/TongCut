/// Classic computer-vision motion tracker (no AI, no ML model):
/// normalised cross-correlation (NCC) template matching over luma
/// frames, with velocity prediction, sub-pixel parabolic refinement,
/// a guarded template update, and honest confidence / lost flags.
///
/// Point tracking follows a small patch around a seed point. Object
/// tracking follows a user-drawn rectangle and also searches a small
/// set of scales, so the attached layer can follow size change.
/// Rotation is not estimated by NCC translation search (a 2-point
/// track via [MotionTrack.fromPointPair] is the rotation route);
/// samples therefore carry rotation 0 and the UI must not claim
/// otherwise.
///
/// Limits, honestly: template matching assumes the patch keeps its
/// appearance — heavy occlusion, motion blur, lighting change or
/// out-of-plane rotation drop confidence and the sample is flagged
/// low-confidence (position held at the prediction) instead of
/// silently attaching a layer to garbage. Search is windowed around
/// the velocity prediction, so very fast motion between sampled
/// frames can leave the window; sample denser for fast subjects.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'geometry.dart';
import 'tracking.dart';

/// One luma (grayscale) frame, row-major, 1 byte per pixel.
class GrayFrame {
  GrayFrame({required this.width, required this.height, required this.luma}) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('frame size must be positive, got ${width}x$height');
    }
    if (luma.length != width * height) {
      throw ArgumentError(
        'luma length ${luma.length} != $width*$height',
      );
    }
  }

  /// Builds a luma frame from packed RGBA bytes (Rec. 601 weights,
  /// the same luma the preview shader uses).
  factory GrayFrame.fromRgba(int width, int height, Uint8List rgba) {
    if (rgba.length < width * height * 4) {
      throw ArgumentError('rgba length ${rgba.length} too small');
    }
    final luma = Uint8List(width * height);
    for (var i = 0; i < width * height; i++) {
      final o = i * 4;
      luma[i] = (0.299 * rgba[o] + 0.587 * rgba[o + 1] + 0.114 * rgba[o + 2])
          .round()
          .clamp(0, 255);
    }
    return GrayFrame(width: width, height: height, luma: luma);
  }

  final int width;
  final int height;
  final Uint8List luma;

  int at(int x, int y) => luma[y * width + x];
}

/// Tracker tuning. Defaults suit 160-480px-wide sampled frames.
class CvTrackerSettings {
  const CvTrackerSettings({
    this.searchRadiusPx = 24,
    this.lostThreshold = 0.45,
    this.templateUpdateRate = 0.08,
  });

  /// Search window half-size around the predicted position, pixels
  /// of the sampled frame. Larger = faster motion tolerated, slower
  /// and more false matches.
  final int searchRadiusPx;

  /// NCC below this = lost: position holds at the prediction,
  /// confidence reports the (low) score, template is not updated.
  final double lostThreshold;

  /// Guarded template adaptation per confident frame (0 = frozen
  /// template). Small so drift cannot run away.
  final double templateUpdateRate;
}

class _Template {
  _Template(this.width, this.height, this.pixels)
      : mean = pixels.fold(0.0, (sum, v) => sum + v) / pixels.length {
    var sumSq = 0.0;
    for (final v in pixels) {
      sumSq += (v - mean) * (v - mean);
    }
    norm = math.sqrt(sumSq);
  }

  final int width;
  final int height;

  /// Template luma, row-major; mutated by guarded updates.
  final Float64List pixels;
  double mean;
  late double norm;

  void refreshStats() {
    mean = pixels.fold(0.0, (sum, v) => sum + v) / pixels.length;
    var sumSq = 0.0;
    for (final v in pixels) {
      sumSq += (v - mean) * (v - mean);
    }
    norm = math.sqrt(sumSq);
  }
}

/// Extracts a template centred at ([cx], [cy]) with half-size
/// ([halfW], [halfH]), clamped inside the frame. Returns the
/// template and its actual centre (clamping can shift it).
({_Template template, double cx, double cy}) _extract(
  GrayFrame frame,
  double cx,
  double cy,
  int halfW,
  int halfH,
) {
  final w = halfW * 2 + 1;
  final h = halfH * 2 + 1;
  if (w > frame.width || h > frame.height) {
    throw ArgumentError(
      'template ${w}x$h does not fit frame ${frame.width}x${frame.height}',
    );
  }
  final left = (cx.round() - halfW).clamp(0, frame.width - w);
  final top = (cy.round() - halfH).clamp(0, frame.height - h);
  final pixels = Float64List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      pixels[y * w + x] = frame.at(left + x, top + y).toDouble();
    }
  }
  return (
    template: _Template(w, h, pixels),
    cx: left + halfW.toDouble(),
    cy: top + halfH.toDouble(),
  );
}

/// NCC of [template] against [frame] with template top-left at
/// ([left], [top]), optionally sampling the frame patch scaled by
/// [scale] (object tracking: template fixed, patch grows/shrinks).
/// Returns -1..1; a flat patch or flat template scores 0 (no
/// feature to lock onto — honestly unconfident, never a fake 1).
double _ncc(
  GrayFrame frame,
  _Template template,
  double centreX,
  double centreY,
  double scale,
) {
  if (template.norm < 1e-6) return 0;
  final halfW = (template.width - 1) / 2;
  final halfH = (template.height - 1) / 2;
  // Patch mean / norm first (two passes; templates are small).
  var sum = 0.0;
  final count = template.width * template.height;
  for (var y = 0; y < template.height; y++) {
    final fy = (centreY + (y - halfH) * scale).round();
    if (fy < 0 || fy >= frame.height) return -1;
    for (var x = 0; x < template.width; x++) {
      final fx = (centreX + (x - halfW) * scale).round();
      if (fx < 0 || fx >= frame.width) return -1;
      sum += frame.at(fx, fy);
    }
  }
  final patchMean = sum / count;
  var cross = 0.0;
  var patchSq = 0.0;
  var i = 0;
  for (var y = 0; y < template.height; y++) {
    final fy = (centreY + (y - halfH) * scale).round();
    for (var x = 0; x < template.width; x++, i++) {
      final fx = (centreX + (x - halfW) * scale).round();
      final patchDelta = frame.at(fx, fy) - patchMean;
      cross += (template.pixels[i] - template.mean) * patchDelta;
      patchSq += patchDelta * patchDelta;
    }
  }
  if (patchSq < 1e-6) return 0;
  return cross / (template.norm * math.sqrt(patchSq));
}

/// Parabolic sub-pixel offset from three scores around a peak.
double _parabolic(double before, double peak, double after) {
  final denominator = before - 2 * peak + after;
  if (denominator >= -1e-9) return 0;
  return (0.5 * (before - after) / denominator).clamp(-1, 1).toDouble();
}

class _Match {
  const _Match(this.cx, this.cy, this.scale, this.score);
  final double cx;
  final double cy;
  final double scale;
  final double score;
}

/// Searches [frame] for [template] around the prediction, over
/// [scales] (relative patch scale), coarse-to-fine: integer search
/// in the window, then parabolic sub-pixel refinement.
_Match _search(
  GrayFrame frame,
  _Template template,
  double predictX,
  double predictY,
  int searchRadius,
  List<double> scales,
) {
  var best = const _Match(0, 0, 1, -2);
  final centreX = predictX.round();
  final centreY = predictY.round();
  for (final scale in scales) {
    for (var dy = -searchRadius; dy <= searchRadius; dy++) {
      for (var dx = -searchRadius; dx <= searchRadius; dx++) {
        final cx = (centreX + dx).toDouble();
        final cy = (centreY + dy).toDouble();
        final score = _ncc(frame, template, cx, cy, scale);
        if (score > best.score) best = _Match(cx, cy, scale, score);
      }
    }
  }
  if (best.score <= -1) return best;
  // Sub-pixel refinement on the winning scale.
  final left = _ncc(frame, template, best.cx - 1, best.cy, best.scale);
  final right = _ncc(frame, template, best.cx + 1, best.cy, best.scale);
  final up = _ncc(frame, template, best.cx, best.cy - 1, best.scale);
  final down = _ncc(frame, template, best.cx, best.cy + 1, best.scale);
  return _Match(
    best.cx + _parabolic(left, best.score, right),
    best.cy + _parabolic(up, best.score, down),
    best.scale,
    best.score,
  );
}

void _updateTemplate(
  GrayFrame frame,
  _Template template,
  _Match match,
  double rate,
) {
  if (rate <= 0) return;
  final halfW = (template.width - 1) / 2;
  final halfH = (template.height - 1) / 2;
  var i = 0;
  for (var y = 0; y < template.height; y++) {
    final fy = (match.cy + (y - halfH) * match.scale).round();
    for (var x = 0; x < template.width; x++, i++) {
      final fx = (match.cx + (x - halfW) * match.scale).round();
      if (fx < 0 || fx >= frame.width || fy < 0 || fy >= frame.height) {
        continue;
      }
      template.pixels[i] += rate * (frame.at(fx, fy) - template.pixels[i]);
    }
  }
  template.refreshStats();
}

MotionTrack _track(
  List<GrayFrame> frames,
  List<Duration> times,
  Vec2 seedNormalized,
  int halfW,
  int halfH,
  CvTrackerSettings settings,
  bool searchScale,
) {
  if (frames.length != times.length || frames.isEmpty) {
    throw ArgumentError('frames and times must align and be non-empty');
  }
  for (var i = 1; i < times.length; i++) {
    if (times[i] <= times[i - 1]) {
      throw ArgumentError('sample times must strictly increase');
    }
  }
  final first = frames.first;
  for (final frame in frames) {
    if (frame.width != first.width || frame.height != first.height) {
      throw ArgumentError('all sampled frames must share one size');
    }
  }
  final extracted = _extract(
    first,
    seedNormalized.x * first.width,
    seedNormalized.y * first.height,
    halfW,
    halfH,
  );
  final template = extracted.template;
  if (template.norm < 1e-6) {
    throw ArgumentError(
      'seed patch is flat (no texture to track); pick a point on '
      'the subject with visible detail',
    );
  }
  var cx = extracted.cx;
  var cy = extracted.cy;
  var velocityX = 0.0;
  var velocityY = 0.0;
  var scale = 1.0;
  final samples = <TrackSample>[
    TrackSample(
      time: times.first,
      position: Vec2(cx / first.width, cy / first.height),
      confidence: 1,
    ),
  ];
  const scaleSteps = [0.92, 0.96, 1.0, 1.04, 1.09];
  for (var i = 1; i < frames.length; i++) {
    final frame = frames[i];
    final predictX = cx + velocityX;
    final predictY = cy + velocityY;
    final match = _search(
      frame,
      template,
      predictX,
      predictY,
      settings.searchRadiusPx,
      searchScale ? [for (final step in scaleSteps) scale * step] : [1.0],
    );
    final confidence = match.score.clamp(0, 1).toDouble();
    if (match.score < settings.lostThreshold) {
      // Lost: hold the prediction, report the low score, keep the
      // template frozen so re-acquisition matches the real subject.
      cx = predictX.clamp(0, frame.width - 1).toDouble();
      cy = predictY.clamp(0, frame.height - 1).toDouble();
      velocityX = 0;
      velocityY = 0;
    } else {
      velocityX = match.cx - cx;
      velocityY = match.cy - cy;
      cx = match.cx;
      cy = match.cy;
      scale = match.scale;
      if (match.score > 0.8) {
        _updateTemplate(frame, template, match, settings.templateUpdateRate);
      }
    }
    samples.add(
      TrackSample(
        time: times[i],
        position: Vec2(cx / frame.width, cy / frame.height),
        scale: scale,
        confidence: confidence,
      ),
    );
  }
  return MotionTrack(samples: samples);
}

/// Point tracking: follows the patch around [seed] (normalised
/// frame coordinates at [times.first]) through [frames].
/// [templateRadiusPx] is the patch half-size in sampled-frame
/// pixels (clamped to the frame).
MotionTrack trackPoint({
  required List<GrayFrame> frames,
  required List<Duration> times,
  required Vec2 seed,
  int templateRadiusPx = 10,
  CvTrackerSettings settings = const CvTrackerSettings(),
}) {
  if (frames.isEmpty) throw ArgumentError('no frames to track');
  final half = templateRadiusPx
      .clamp(3, math.min(frames.first.width, frames.first.height) ~/ 2 - 1)
      .toInt();
  return _track(frames, times, seed, half, half, settings, false);
}

/// Object tracking: follows the rectangle centred at [centre] with
/// normalised [widthFraction]/[heightFraction] size, searching
/// scale as well as position; sample scale is the size ratio vs the
/// first frame, for layer attach follow-scale.
MotionTrack trackObject({
  required List<GrayFrame> frames,
  required List<Duration> times,
  required Vec2 centre,
  required double widthFraction,
  required double heightFraction,
  CvTrackerSettings settings = const CvTrackerSettings(),
}) {
  if (frames.isEmpty) throw ArgumentError('no frames to track');
  final first = frames.first;
  final halfW = (widthFraction * first.width / 2)
      .round()
      .clamp(4, first.width ~/ 2 - 1)
      .toInt();
  final halfH = (heightFraction * first.height / 2)
      .round()
      .clamp(4, first.height ~/ 2 - 1)
      .toInt();
  return _track(frames, times, centre, halfW, halfH, settings, true);
}
