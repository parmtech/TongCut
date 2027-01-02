/// Landmark-guided body reshape warp (slice I, blueprint
/// 4.3): the body-reshape sliders actually render, in the
/// one shared preview/photo/export frame path.
///
/// Method, exactly: the subject is located by classic-CV
/// segmentation ([segmentBodyClassicCv], no body model)
/// seeded from the detected face box; body proportions
/// (chin/shoulders/waist/hips/legs/head) are estimated
/// from the face box + mask bounding box — a proportional
/// prior, NOT body landmarks. The warp is an inverse-mapped
/// horizontal pull toward the body axis with Gaussian
/// vertical bands per parameter (slim/waist/shoulders/
/// hips), a vertical leg stretch below the hips, and a
/// radial head shrink around the face centre. Pull strength
/// is gated by a dilated mask-influence field so distant
/// background is untouched and the silhouette edge samples
/// real background (no smeared halo of subject colour).
///
/// Honest limits, labelled in [BodyReshapeResult.notes] and
/// the panel: approximation only. It assumes one upright
/// subject roughly facing the camera with the body below
/// the face in frame; seated/profile/occluded/multi-person
/// shots warp wrongly or are refused when segmentation
/// confidence is too low. Positive strength always means
/// "narrower / longer legs / smaller head" (the beauty
/// convention of the existing sliders); there is no
/// widening direction. Real-face/device quality NOT RUN;
/// proof is synthetic-fixture pixel tests.
library;

import 'dart:math' as math;

import 'beauty_params.dart';
import 'body_segmentation.dart';
import 'pipeline.dart' show RgbaImage;

/// Outcome of one body-reshape render.
class BodyReshapeResult {
  const BodyReshapeResult({
    required this.image,
    required this.applied,
    required this.mask,
    required this.notes,
  });

  final RgbaImage image;

  /// True only when pixels were actually warped.
  final bool applied;

  /// Segmentation used (null when refused before segmenting).
  final BodyMask? mask;
  final List<String> notes;
}

/// True when any body-reshape slider is non-zero.
bool bodyReshapeActive(BeautySettings settings) =>
    BeautyParameter.inCategory(BeautyCategory.bodyReshape)
        .any((p) => settings.strengthOf(p) > 0);

const String bodyReshapeLabel = 'Body reshape rendered with classic on-device '
    'segmentation + face-guided proportions (no body '
    'model); an approximation, best with the whole body '
    'visible against a different background.';

/// Renders body reshape for [settings] onto [image].
///
/// [faceBox] is the normalised (left, top, right, bottom)
/// of the largest detected face, when one is available; it
/// seeds segmentation and the proportion prior. Without a
/// face, [backgroundFrames]/[previousFrame] must carry the
/// segmentation and proportions come from the mask box;
/// with neither, reshape is refused labelled (never a
/// blind centre warp presented as body reshape).
BodyReshapeResult applyBodyReshape(
  RgbaImage image,
  BeautySettings settings, {
  ({double left, double top, double right, double bottom})? faceBox,
  List<RgbaImage> backgroundFrames = const [],
  RgbaImage? previousFrame,
}) {
  if (!bodyReshapeActive(settings)) {
    return BodyReshapeResult(
      image: image,
      applied: false,
      mask: null,
      notes: const [],
    );
  }
  if (faceBox == null && backgroundFrames.isEmpty && previousFrame == null) {
    return BodyReshapeResult(
      image: image,
      applied: false,
      mask: null,
      notes: const [
        'Body reshape not rendered: no face detected and no '
            'background/motion reference to segment the body '
            'from (classic segmentation needs one of them).',
      ],
    );
  }
  final seed = faceBox == null
      ? null
      : bodySeedFromFaceBox(
          faceLeft: faceBox.left,
          faceTop: faceBox.top,
          faceRight: faceBox.right,
          faceBottom: faceBox.bottom,
        );
  final mask = segmentBodyClassicCv(
    image,
    backgroundFrames: backgroundFrames,
    previousFrame: previousFrame,
    seed: seed,
  );
  if (!mask.usable) {
    return BodyReshapeResult(
      image: image,
      applied: false,
      mask: mask,
      notes: [
        'Body reshape not rendered: segmentation confidence '
            'too low (${(mask.confidence * 100).round()}%, '
            'coverage ${(mask.coverage * 100).round()}%) to '
            'warp safely. Try a plainer background or keep '
            'the whole body in frame.',
      ],
    );
  }

  // Proportion prior: face box when present, else mask box.
  final axisX =
      faceBox != null ? (faceBox.left + faceBox.right) / 2 : mask.centreX;
  final double headTop, chinY, headCentreY;
  if (faceBox != null) {
    headTop =
        math.max(0.0, faceBox.top - 0.18 * (faceBox.bottom - faceBox.top));
    chinY = faceBox.bottom;
    headCentreY = (faceBox.top + faceBox.bottom) / 2;
  } else {
    final h = math.max(mask.bottom - mask.top, 0.1);
    headTop = mask.top;
    chinY = mask.top + 0.15 * h;
    headCentreY = mask.top + 0.075 * h;
  }
  final bodyBottom = math.max(mask.bottom, chinY + 0.1);
  final bodySpan = math.max(bodyBottom - chinY, 0.05);
  final shoulderY = chinY + 0.10 * bodySpan;
  final waistY = chinY + 0.42 * bodySpan;
  final hipY = chinY + 0.58 * bodySpan;

  double s(BeautyParameter p) => settings.normalised(p);
  final slim = s(BeautyParameter.bodySlim);
  final waist = s(BeautyParameter.waistReshape);
  final shoulder = s(BeautyParameter.shoulderReshape);
  final hip = s(BeautyParameter.hipReshape);
  final leg = s(BeautyParameter.legLengthen);
  final head = s(BeautyParameter.headSize);

  double gauss(double v, double centre, double sigma) {
    final d = (v - centre) / math.max(sigma, 1e-6);
    return math.exp(-d * d);
  }

  double pullAt(double ny) {
    if (ny < chinY - 0.02) return 0;
    final belowChin =
        ((ny - chinY) / (0.08 * bodySpan + 0.01)).clamp(0.0, 1.0).toDouble();
    return belowChin *
        (0.20 * slim +
            0.22 * waist * gauss(ny, waistY, 0.13 * bodySpan) +
            0.16 * shoulder * gauss(ny, shoulderY, 0.10 * bodySpan) +
            0.18 * hip * gauss(ny, hipY, 0.12 * bodySpan));
  }

  // Mask influence: dilated/blurred alpha so the warp fades
  // out into the background instead of tearing at the edge.
  // Computed on a bounded grid and sampled bilinearly —
  // full-resolution blur per export frame is too slow.
  final influence = _DilatedInfluence(mask);

  final out = image.copy();
  final headRx = faceBox != null
      ? math.max((faceBox.right - faceBox.left) * 0.62, 0.03)
      : math.max((mask.right - mask.left) * 0.22, 0.03);
  final headRy = math.max((chinY - headTop) * 0.62, 0.03);

  double sample(int c, double nx, double ny) {
    final fx = (nx * image.width - 0.5).clamp(0.0, image.width - 1.0);
    final fy = (ny * image.height - 0.5).clamp(0.0, image.height - 1.0);
    final x0 = fx.floor(), y0 = fy.floor();
    final x1 = math.min(x0 + 1, image.width - 1);
    final y1 = math.min(y0 + 1, image.height - 1);
    final tx = fx - x0, ty = fy - y0;
    double v(int x, int y) => image.channel(x, y, c).toDouble();
    return (v(x0, y0) * (1 - tx) + v(x1, y0) * tx) * (1 - ty) +
        (v(x0, y1) * (1 - tx) + v(x1, y1) * tx) * ty;
  }

  // Warp only inside the mask bbox expanded by the
  // influence falloff (head shrink may reach slightly
  // above the mask top); elsewhere pixels are untouched.
  final marginX = 0.06, marginY = 0.06;
  final x0 =
      ((mask.left - marginX) * image.width).floor().clamp(0, image.width - 1);
  final x1 =
      ((mask.right + marginX) * image.width).ceil().clamp(0, image.width - 1);
  final y0 = ((math.min(mask.top, headTop) - marginY) * image.height)
      .floor()
      .clamp(0, image.height - 1);
  final y1 = ((mask.bottom + marginY) * image.height)
      .ceil()
      .clamp(0, image.height - 1);
  for (var y = y0; y <= y1; y++) {
    final ny = (y + 0.5) / image.height;
    final pull = pullAt(ny);
    for (var x = x0; x <= x1; x++) {
      final nx = (x + 0.5) / image.width;
      final inf = influence.at(nx, ny);
      var sx = nx, sy = ny;
      if (pull > 0 && inf > 0.01) {
        sx = axisX + (nx - axisX) * (1 + pull * inf);
      }
      if (leg > 0 && ny > hipY && inf > 0.01) {
        // Stretch legs: output below the hip samples higher.
        final stretched = hipY + (ny - hipY) / (1 + 0.30 * leg);
        sy = ny + (stretched - ny) * inf;
      }
      if (head > 0) {
        final dx = (nx - axisX) / headRx;
        final dy = (ny - headCentreY) / headRy;
        final d2 = dx * dx + dy * dy;
        if (d2 < 1.44) {
          final w = math.max(0.0, 1 - d2 / 1.44);
          final k = 1 + 0.20 * head * w;
          sx = axisX + (sx - axisX) * k;
          sy = headCentreY + (sy - headCentreY) * k;
        }
      }
      if (sx == nx && sy == ny) continue;
      final o = (y * image.width + x) * 4;
      for (var c = 0; c < 3; c++) {
        out.pixels[o + c] = sample(c, sx, sy).round().clamp(0, 255);
      }
    }
  }

  return BodyReshapeResult(
    image: out,
    applied: true,
    mask: mask,
    notes: [
      bodyReshapeLabel,
      if (mask.confidence < 0.55)
        'Segmentation confidence is modest '
            '(${(mask.confidence * 100).round()}%); edges may '
            'warp imperfectly.',
      if (faceBox == null)
        'No face seed: proportions estimated from the '
            'segmented silhouette only.',
    ],
  );
}

/// Blurred (dilated) mask alpha in 0..1 on a bounded grid:
/// two separable box-blur passes over a downsampled mask,
/// then a soft ramp so the warp is full-strength on the
/// subject and fades outside. Sampled bilinearly.
class _DilatedInfluence {
  _DilatedInfluence(BodyMask mask) {
    final scale = math.min(
      1.0,
      192 / math.max(mask.width, mask.height),
    );
    gw = math.max(8, (mask.width * scale).round());
    gh = math.max(8, (mask.height * scale).round());
    var src = List<double>.filled(gw * gh, 0);
    for (var gy = 0; gy < gh; gy++) {
      final sy =
          ((gy + 0.5) * mask.height / gh).floor().clamp(0, mask.height - 1);
      for (var gx = 0; gx < gw; gx++) {
        final sx =
            ((gx + 0.5) * mask.width / gw).floor().clamp(0, mask.width - 1);
        src[gy * gw + gx] = mask.alpha[sy * mask.width + sx] / 255.0;
      }
    }
    final radius = math.max(2, (gw * 0.02).round());
    for (var pass = 0; pass < 2; pass++) {
      final tmp = List<double>.filled(gw * gh, 0);
      for (var y = 0; y < gh; y++) {
        var acc = 0.0;
        for (var d = -radius; d <= radius; d++) {
          acc += src[y * gw + d.clamp(0, gw - 1)];
        }
        for (var x = 0; x < gw; x++) {
          tmp[y * gw + x] = acc / (2 * radius + 1);
          acc -= src[y * gw + (x - radius).clamp(0, gw - 1)];
          acc += src[y * gw + (x + radius + 1).clamp(0, gw - 1)];
        }
      }
      final dst = List<double>.filled(gw * gh, 0);
      for (var x = 0; x < gw; x++) {
        var acc = 0.0;
        for (var d = -radius; d <= radius; d++) {
          acc += tmp[d.clamp(0, gh - 1) * gw + x];
        }
        for (var y = 0; y < gh; y++) {
          dst[y * gw + x] = acc / (2 * radius + 1);
          acc -= tmp[(y - radius).clamp(0, gh - 1) * gw + x];
          acc += tmp[(y + radius + 1).clamp(0, gh - 1) * gw + x];
        }
      }
      src = dst;
    }
    values = [for (final v in src) (v * 1.6).clamp(0.0, 1.0).toDouble()];
  }

  late final int gw;
  late final int gh;
  late final List<double> values;

  double at(double nx, double ny) {
    final gx = (nx * gw - 0.5).clamp(0.0, gw - 1.0).toDouble();
    final gy = (ny * gh - 0.5).clamp(0.0, gh - 1.0).toDouble();
    final x0 = gx.floor(), y0 = gy.floor();
    final x1 = math.min(x0 + 1, gw - 1), y1 = math.min(y0 + 1, gh - 1);
    final tx = gx - x0, ty = gy - y0;
    return (values[y0 * gw + x0] * (1 - tx) + values[y0 * gw + x1] * tx) *
            (1 - ty) +
        (values[y1 * gw + x0] * (1 - tx) + values[y1 * gw + x1] * tx) * ty;
  }
}
