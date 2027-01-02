/// Slice A shaped-transition preview model: measured xfade
/// geometry (docs/PREVIEW_PARITY.md). Values pinned here are the
/// FFmpeg 9.1 synthetic-frame measurements the model was fitted
/// to; tool/xfade_parity_check.dart re-measures mean alpha diff.
library;

import 'package:tongcut_motion/tongcut_motion.dart';

import '../harness.dart';

void runXfadePreviewSuite(Harness h) {
  double alpha(String name, double p, double u, double v) =>
      xfadePreviewAt(name, p, u, v, aspect: 64 / 48).incomingAlpha;

  h.test('xfade preview: every pack primitive is shaped', () {
    for (final name in kXfadePrimitiveNames) {
      if (name == 'fade') continue;
      h.expectTrue(xfadePreviewIsShaped(name), name);
    }
  });

  h.test('xfade preview: smooth/vert cosine windows measured', () {
    // smoothleft p=0.5 row: u=0 -> 0, 0.25 -> 0.15, 0.5 -> 0.5,
    // 0.75 -> 0.84, 1 -> 1 (FFmpeg synthetic).
    h.expectClose(alpha('smoothleft', 0.5, 0, 0.5), 0, 0.01);
    h.expectClose(alpha('smoothleft', 0.5, 0.25, 0.5), 0.15, 0.01);
    h.expectClose(alpha('smoothleft', 0.5, 0.5, 0.5), 0.5, 0.01);
    h.expectClose(alpha('smoothleft', 0.5, 0.75, 0.5), 0.85, 0.01);
    h.expectClose(alpha('smoothleft', 0.5, 1, 0.5), 1, 0.01);
    // smoothup is the vertical twin (previously generic blend).
    h.expectClose(alpha('smoothup', 0.5, 0.5, 0.75), 0.85, 0.01);
    h.expectClose(alpha('smoothdown', 0.5, 0.5, 0.25), 0.85, 0.01);
    // vertopen p=0.5: centre 1, quarter 0.5, edge 0.
    h.expectClose(alpha('vertopen', 0.5, 0.5, 0.5), 1, 0.01);
    h.expectClose(alpha('vertopen', 0.5, 0.25, 0.5), 0.5, 0.01);
    h.expectClose(alpha('vertopen', 0.5, 0, 0.5), 0, 0.01);
    h.expectClose(alpha('horzclose', 0.5, 0.5, 0.5), 0, 0.01);
    h.expectClose(alpha('horzclose', 0.5, 0.5, 0), 1, 0.01);
  });

  h.test('xfade preview: diag corners and squeeze bands', () {
    // diagtl reveals from bottom-right; diagbr from top-left.
    h.expectClose(alpha('diagtl', 0.75, 0, 0.5), 0.5, 0.1);
    h.expectClose(alpha('diagtl', 0.75, 0.5, 0.5), 0.85, 0.06);
    h.expectTrue(alpha('diagbr', 0.75, 0, 0) > alpha('diagbr', 0.75, 1, 1));
    h.expectTrue(alpha('diagbl', 0.75, 1, 0) > alpha('diagbl', 0.75, 0, 1));
    h.expectTrue(alpha('diagtr', 0.75, 0, 1) > alpha('diagtr', 0.75, 1, 0));
    // squeezeh: top/bottom bands (measured; old preview had
    // side bands, which is squeezev).
    h.expectEq(alpha('squeezeh', 0.5, 0.5, 0.1), 1);
    h.expectEq(alpha('squeezeh', 0.5, 0.5, 0.5), 0);
    h.expectEq(alpha('squeezeh', 0.5, 0.1, 0.5), 0);
    h.expectEq(alpha('squeezev', 0.5, 0.1, 0.5), 1);
    h.expectEq(alpha('squeezev', 0.5, 0.5, 0.5), 0);
  });

  h.test('xfade preview: fadeblack is not half-and-half', () {
    // Measured FFmpeg (slice F table): outgoing gone by
    // p=0.2, incoming 0.29 at p=0.5.
    h.expectClose(fadeThroughOutgoingFactor(0.2), 0, 0.01);
    h.expectClose(fadeThroughIncomingFactor(0.5), 0.29, 0.01);
    h.expectClose(fadeThroughIncomingFactor(0.8), 0.782, 0.01);
    final sample = xfadePreviewAt('fadeblack', 0.5, 0.5, 0.5);
    h.expectClose(sample.incomingAlpha, 0.29, 0.01);
    // Overlay + incoming composite to black remainder.
    h.expectTrue(sample.overlayAlpha > 0.9);
    h.expectEq(sample.overlayRgb, 0x000000);
    final white = xfadePreviewAt('fadewhite', 0.5, 0.5, 0.5);
    h.expectEq(white.overlayRgb, 0xFFFFFF);
  });

  h.test('xfade preview: dissolve hash matches FFmpeg thresholds', () {
    // Measured thresholds, first row (binary-searched vs FFmpeg
    // xfade dissolve, 64x48): float32 sin hash.
    final measured = [
      0.004,
      0.941,
      0.082,
      0.582,
      0.363,
      0.332,
      0.465,
      0.988,
      0.176,
      0.426,
      0.762,
      0.816,
      0.324,
      0.027,
      0.152,
      0.441,
    ];
    for (var x = 0; x < measured.length; x++) {
      h.expectClose(dissolveThreshold(x, 0), measured[x], 0.01, 'x=$x');
    }
    // Nested: on at p=0.25 stays on at p=0.5.
    for (var y = 0; y < 24; y++) {
      for (var x = 0; x < 32; x++) {
        final early =
            xfadePreviewAt('dissolve', 0.25, 0, 0, pixelX: x, pixelY: y);
        final late =
            xfadePreviewAt('dissolve', 0.5, 0, 0, pixelX: x, pixelY: y);
        if (early.incomingAlpha > 0) {
          h.expectEq(late.incomingAlpha, 1);
        }
      }
    }
  });

  h.test('xfade preview: crop/zoomin/radial phases', () {
    // rectcrop first half: no incoming, black outside crop.
    final early = xfadePreviewAt('rectcrop', 0.25, 0, 0);
    h.expectEq(early.incomingAlpha, 0);
    h.expectEq(early.overlayAlpha, 1);
    final earlyCentre = xfadePreviewAt('rectcrop', 0.25, 0.5, 0.5);
    h.expectEq(earlyCentre.overlayAlpha, 0);
    // Second half: incoming inside crop over black.
    final late = xfadePreviewAt('rectcrop', 0.75, 0.5, 0.5);
    h.expectEq(late.incomingAlpha, 1);
    h.expectEq(late.overlayAlpha, 1);
    // zoomin: nothing incoming in the first half (measured).
    h.expectEq(alpha('zoomin', 0.25, 0.5, 0.5), 0);
    h.expectClose(alpha('zoomin', 0.75, 0.5, 0.5), 0.5, 0.01);
    // radial: right side revealed before left at p=0.5.
    h.expectTrue(
        alpha('radial', 0.5, 0.9, 0.5) > alpha('radial', 0.5, 0.1, 0.5));
    // circleopen centre lags: p=0.25 centre ~0.15 measured.
    h.expectClose(alpha('circleopen', 0.25, 0.5, 0.5), 0.15, 0.06);
    h.expectClose(alpha('circleopen', 0.5, 0.5, 0.5), 1, 0.01);
  });

  h.test('xfade preview: distance threshold and slice strips exact', () {
    // Distance: alpha = p until p > 1 - d_yuv, then 1.
    double dist(double p, double d) => xfadePreviewAt(
          'distance',
          p,
          0.5,
          0.5,
          colourDistance: d,
        ).incomingAlpha;
    h.expectClose(dist(0.1, 219 / 255), 0.1, 0.001);
    h.expectEq(dist(0.25, 219 / 255), 1);
    h.expectClose(dist(0.5, 0.216), 0.5, 0.001);
    h.expectEq(dist(0.8, 0.216), 1);
    // Slices: 10 strips, rightmost first for hlslice; at
    // p=0.5 strips 7-9 full, strip 0 empty, strip 5 partial
    // from its left edge (measured coverage 0.72).
    h.expectEq(alpha('hlslice', 0.5, 0.95, 0.5), 1);
    h.expectEq(alpha('hlslice', 0.5, 0.05, 0.5), 0);
    h.expectEq(alpha('hlslice', 0.5, 0.55, 0.5), 1);
    h.expectEq(alpha('hlslice', 0.5, 0.59, 0.5), 0);
    h.expectEq(alpha('hrslice', 0.5, 0.05, 0.5), 1);
    h.expectEq(alpha('vuslice', 0.5, 0.5, 0.95), 1);
    h.expectEq(alpha('vdslice', 0.5, 0.5, 0.05), 1);
    // Fadegrays saturation dip.
    h.expectClose(fadegraysSaturationFactor(0.2), 0.02, 0.01);
    h.expectClose(fadegraysSaturationFactor(0.5), 0.34, 0.01);
  });

  h.test('xfade preview: slice H sampling terms measured', () {
    // Fadegrays sides isolated (red<->grey): outgoing grey by
    // p=0.2, incoming re-saturates sin^2 to full by p=0.8.
    h.expectClose(fadegraysOutgoingSaturationFactor(0.1), 0.5, 0.01);
    h.expectEq(fadegraysOutgoingSaturationFactor(0.2), 0);
    h.expectClose(fadegraysIncomingSaturationFactor(0.5), 0.691, 0.01);
    h.expectEq(fadegraysIncomingSaturationFactor(0.8), 1);
    final grey = xfadePreviewAt('fadegrays', 0.5, 0.5, 0.5);
    h.expectEq(grey.outgoingDesaturationFactor, 0);
    h.expectClose(grey.desaturationFactor, 0.691, 0.01);
    // Squeeze outgoing scaled into the centre band.
    h.expectClose(
        xfadePreviewAt('squeezeh', 0.5, 0.5, 0.5).outgoingScaleY, 0.5, 0.001);
    h.expectClose(
        xfadePreviewAt('squeezev', 0.25, 0.5, 0.5).outgoingScaleX, 0.75, 0.001);
    // Zoomin outgoing magnifies 2x at p=0.25, matches the
    // incoming scale under the second-half fade.
    h.expectClose(
        xfadePreviewAt('zoomin', 0.25, 0.5, 0.5).outgoingScaleX, 2, 0.001);
    final zoomLate = xfadePreviewAt('zoomin', 0.75, 0.5, 0.5);
    h.expectClose(zoomLate.outgoingScaleX, zoomLate.incomingScale, 0.001);
    // Pixelize integer cell grid (64px: 27 cells at p=0.5,
    // 53 at p=0.25, measured cell means on coordinate frame).
    h.expectEq(pixelizeCellCount(64, 0.5), 27);
    h.expectEq(pixelizeCellCount(64, 0.25), 53);
    h.expectEq(pixelizeCellCount(320, 0.5), 27);
  });

  h.test('xfade preview: endpoints are exact for all primitives', () {
    for (final name in kXfadePrimitiveNames) {
      h.expectClose(alpha(name, 1, 0.3, 0.7), 1, 0.001, '$name p=1');
    }
  });
}
