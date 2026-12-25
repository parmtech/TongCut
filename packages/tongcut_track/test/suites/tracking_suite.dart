import 'dart:math' as math;

import 'package:tongcut_track/tongcut_track.dart';

import '../harness.dart';

MotionTrack linearTrack({
  TrackInterpolation interpolation = TrackInterpolation.linear,
}) {
  return MotionTrack(
    interpolation: interpolation,
    samples: const [
      TrackSample(
        time: Duration.zero,
        position: Vec2(0.1, 0.5),
        confidence: 0.95,
      ),
      TrackSample(
        time: Duration(seconds: 1),
        position: Vec2(0.5, 0.5),
        scale: 2,
        rotationRad: 0.2,
        confidence: 0.9,
      ),
      TrackSample(
        time: Duration(seconds: 2),
        position: Vec2(0.9, 0.5),
        scale: 4,
        rotationRad: 0.4,
        confidence: 0.3,
      ),
    ],
  );
}

void trackingSuite(Harness h) {
  h.test('tracking: linear interpolation of pose/confidence/scale', () {
    final pose = linearTrack().evaluate(const Duration(milliseconds: 500));
    h.expectClose(pose.position.x, 0.3, 1e-9);
    h.expectClose(pose.position.y, 0.5, 1e-9);
    // Geometric scale interpolation: 1 -> 2 passes through sqrt(2).
    h.expectClose(pose.scale, math.sqrt(2), 1e-9);
    h.expectClose(pose.rotationRad, 0.1, 1e-9);
    h.expectClose(pose.confidence, 0.925, 1e-9);
    h.expectFalse(pose.isExtrapolated);
  });

  h.test('tracking: extrapolation clamps and is flagged', () {
    final track = linearTrack();
    final before = track.evaluate(const Duration(seconds: -1));
    h.expectClose(before.position.x, 0.1, 1e-9);
    h.expectTrue(before.isExtrapolated);
    final after = track.evaluate(const Duration(seconds: 5));
    h.expectClose(after.position.x, 0.9, 1e-9);
    h.expectTrue(after.isExtrapolated);
  });

  h.test('tracking: hold and catmull-rom interpolation', () {
    final hold = linearTrack(interpolation: TrackInterpolation.hold)
        .evaluate(const Duration(milliseconds: 900));
    h.expectClose(hold.position.x, 0.1, 1e-9);

    final smooth = MotionTrack(
      interpolation: TrackInterpolation.catmullRom,
      samples: const [
        TrackSample(time: Duration.zero, position: Vec2(0, 0)),
        TrackSample(time: Duration(seconds: 1), position: Vec2(0.5, 0.5)),
        TrackSample(time: Duration(seconds: 2), position: Vec2(1, 0)),
      ],
    );
    // Spline passes through its knots.
    final knot = smooth.evaluate(const Duration(seconds: 1));
    h.expectClose(knot.position.x, 0.5, 1e-9);
    h.expectClose(knot.position.y, 0.5, 1e-9);
    final mid = smooth.evaluate(const Duration(milliseconds: 500));
    h.expectTrue(mid.position.y > 0 && mid.position.y < 0.5);
  });

  h.test('tracking: manual correction offsets + drag gesture', () {
    final track = linearTrack().withManualPosition(
      const Duration(seconds: 1),
      const Vec2(0.55, 0.45),
    );
    final at = track.evaluate(const Duration(seconds: 1));
    h.expectClose(at.position.x, 0.55, 1e-9);
    h.expectClose(at.position.y, 0.45, 1e-9);
    // Single correction holds outside its range (constant drift fix).
    final start = track.evaluate(Duration.zero);
    h.expectClose(start.position.x, 0.15, 1e-9);

    // Localize with zero-offset keyframes either side.
    final localized = track
        .withCorrection(const CorrectionKeyframe(time: Duration.zero))
        .withCorrection(
          const CorrectionKeyframe(time: Duration(seconds: 2)),
        );
    h.expectClose(localized.evaluate(Duration.zero).position.x, 0.1, 1e-9);
    h.expectClose(
      localized.evaluate(const Duration(seconds: 1)).position.x,
      0.55,
      1e-9,
    );
    // Half-way to the correction, half the offset applies.
    h.expectClose(
      localized.evaluate(const Duration(milliseconds: 500)).position.x,
      0.325,
      1e-9,
    );
  });

  h.test('tracking: bakeCorrections marks corrected samples', () {
    final baked = linearTrack()
        .withCorrection(
          const CorrectionKeyframe(
            time: Duration(seconds: 1),
            offset: Vec2(0.05, 0),
          ),
        )
        .bakeCorrections();
    h.expectEq(baked.corrections.length, 0);
    h.expectEq(baked.samples[1].source, TrackSampleSource.corrected);
    h.expectClose(baked.samples[1].position.x, 0.55, 1e-9);
    h.expectClose(
      baked.evaluate(const Duration(seconds: 1)).position.x,
      0.55,
      1e-9,
    );
  });

  h.test('tracking: low-confidence spans', () {
    final track = MotionTrack(
      samples: [
        for (var i = 0; i < 6; i++)
          TrackSample(
            time: Duration(seconds: i),
            position: Vec2(i / 10, 0.5),
            confidence: [0.9, 0.4, 0.2, 0.8, 0.1, 0.9][i],
          ),
      ],
    );
    final spans = track.lowConfidenceSpans();
    h.expectEq(spans.length, 2);
    h.expectEq(spans[0].start, const Duration(seconds: 1));
    h.expectEq(spans[0].end, const Duration(seconds: 2));
    h.expectClose(spans[0].minConfidence, 0.2, 1e-9);
    h.expectEq(spans[1].start, const Duration(seconds: 4));
    h.expectClose(track.minConfidence, 0.1, 1e-9);
  });

  h.test('tracking: smoothing preserves manual anchors', () {
    final track = MotionTrack(
      samples: const [
        TrackSample(time: Duration.zero, position: Vec2(0, 0.5)),
        TrackSample(
          time: Duration(milliseconds: 100),
          position: Vec2(0.5, 0.5),
          source: TrackSampleSource.manual,
        ),
        TrackSample(
          time: Duration(milliseconds: 200),
          position: Vec2(0.2, 0.5),
        ),
      ],
    );
    final smoothed = track.smoothed(const Duration(milliseconds: 300));
    h.expectClose(smoothed.samples[1].position.x, 0.5, 1e-9);
    h.expectTrue(smoothed.samples[0].position.x > 0);
  });

  h.test('tracking: point-pair gives scale/rotation/confidence', () {
    MotionTrack point(List<Vec2> positions, double confidence) => MotionTrack(
          samples: [
            for (var i = 0; i < positions.length; i++)
              TrackSample(
                time: Duration(seconds: i),
                position: positions[i],
                confidence: confidence,
              ),
          ],
        );
    final a = point(const [Vec2(0.4, 0.5), Vec2(0.4, 0.5)], 0.9);
    final b = point(const [Vec2(0.6, 0.5), Vec2(0.4, 0.9)], 0.7);
    final pair = MotionTrack.fromPointPair(a, b);
    final pose = pair.evaluate(const Duration(seconds: 1));
    // Pair rotated from horizontal to vertical, doubled in length.
    h.expectClose(pose.scale, 2, 1e-9);
    h.expectClose(pose.rotationRad, math.pi / 2, 1e-9);
    h.expectClose(pose.position.x, 0.4, 1e-9);
    h.expectClose(pose.position.y, 0.7, 1e-9);
    h.expectClose(pose.confidence, 0.7, 1e-9);
  });

  h.test('tracking: attached layer placement', () {
    final placement = attachedLayerPlacement(
      track: linearTrack(),
      time: const Duration(seconds: 1),
      frameWidth: 1920,
      frameHeight: 1080,
      settings: const AttachSettings(baseScale: 0.5),
    );
    h.expectClose(placement.centerPx.x, 960, 1e-9);
    h.expectClose(placement.centerPx.y, 540, 1e-9);
    // base 0.5 x track scale 2 = 1.
    h.expectClose(placement.scale, 1, 1e-9);
    h.expectClose(placement.rotationRad, 0.2, 1e-9);
    h.expectClose(placement.trackConfidence, 0.9, 1e-9);

    final fixed = attachedLayerPlacement(
      track: linearTrack(),
      time: const Duration(seconds: 1),
      frameWidth: 1920,
      frameHeight: 1080,
      settings: const AttachSettings(
        followScale: false,
        followRotation: false,
        offset: Vec2(0.1, 0),
      ),
    );
    h.expectClose(fixed.scale, 1, 1e-9);
    h.expectClose(fixed.rotationRad, 0, 1e-9);
    h.expectClose(fixed.centerPx.x, 0.6 * 1920, 1e-9);
  });

  h.test('tracking: validation + JSON round-trip', () {
    h.expectThrows<ArgumentError>(() => MotionTrack(samples: const []));
    h.expectThrows<ArgumentError>(
      () => MotionTrack(
        samples: const [
          TrackSample(time: Duration.zero, position: Vec2.zero),
          TrackSample(time: Duration.zero, position: Vec2.zero),
        ],
      ),
    );
    final track = linearTrack().withCorrection(
      const CorrectionKeyframe(
        time: Duration(seconds: 1),
        offset: Vec2(0.01, -0.02),
      ),
    );
    final back = MotionTrack.fromJson(track.toJson());
    h.expectEq(back.samples.length, 3);
    h.expectEq(back.corrections.length, 1);
    h.expectClose(
      back.evaluate(const Duration(seconds: 1)).position.x,
      track.evaluate(const Duration(seconds: 1)).position.x,
      1e-12,
    );
  });
}
