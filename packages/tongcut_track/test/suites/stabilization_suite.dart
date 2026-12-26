import 'dart:math' as math;

import 'package:tongcut_track/tongcut_track.dart';

import '../harness.dart';

/// Synthetic shake: alternating ±8px x jitter at 30fps for 2s on top
/// of zero net motion. Smoothing should cancel most of it.
List<FrameMotion> jitterMotions({double amplitude = 8, int frames = 61}) {
  return [
    for (var i = 0; i < frames; i++)
      FrameMotion(
        time: Duration(microseconds: (i * 1000000 / 30).round()),
        dx: i == 0 ? 0 : (i.isOdd ? amplitude : -amplitude),
      ),
  ];
}

void stabilizationSuite(Harness h) {
  h.test('geometry: similarity compose/inverse/segment pair', () {
    const t = SimilarityTransform(
      translation: Vec2(10, -4),
      scale: 2,
      rotationRad: 0.3,
    );
    final p = t.apply(const Vec2(1, 1));
    final back = t.inverse().apply(p);
    h.expectClose(back.x, 1, 1e-9);
    h.expectClose(back.y, 1, 1e-9);
    final composed = t.compose(t.inverse());
    h.expectClose(composed.scale, 1, 1e-9);
    h.expectClose(composed.translation.x, 0, 1e-9);

    final fromPair = SimilarityTransform.fromSegmentPair(
      fromA: const Vec2(0, 0),
      fromB: const Vec2(1, 0),
      toA: const Vec2(0, 0),
      toB: const Vec2(0, 2),
    );
    h.expectClose(fromPair.scale, 2, 1e-9);
    h.expectClose(fromPair.rotationRad, math.pi / 2, 1e-9);

    // Shortest-arc rotation lerp crosses the ±π seam the short way.
    const a = SimilarityTransform(rotationRad: math.pi - 0.1);
    const b = SimilarityTransform(rotationRad: -math.pi + 0.1);
    h.expectClose(a.lerpTo(b, 0.5).rotationRad.abs(), math.pi, 1e-9);
  });

  h.test('stabilization: jitter path is smoothed toward zero', () {
    final plan = planStabilization(
      motions: jitterMotions(),
      frameWidth: 1920,
      frameHeight: 1080,
    );
    h.expectEq(plan.corrections.length, 61);
    // Correction must oppose the jitter: max |dx| near amplitude,
    // and corrected path (path+correction) far flatter than raw.
    h.expectTrue(plan.maxCorrectionPx > 4, 'correction should be real');
    h.expectTrue(plan.maxCorrectionPx <= 8.01);
    // Zoom needed for 8px on 1920 wide is tiny.
    h.expectTrue(plan.requiredZoom > 1 && plan.requiredZoom < 1.02);
    h.expectFalse(plan.hasResidualBorder);
    h.expectTrue(plan.cropWidth < 1920 && plan.cropWidth.isEven);
  });

  h.test('stabilization: constant pan is preserved, not fought', () {
    // Steady 2px/frame pan: smoothed path ≈ actual path in the
    // middle, so mid-clip correction ≈ 0.
    final motions = [
      for (var i = 0; i < 91; i++)
        FrameMotion(
          time: Duration(microseconds: (i * 1000000 / 30).round()),
          dx: i == 0 ? 0 : 2,
        ),
    ];
    final plan = planStabilization(
      motions: motions,
      frameWidth: 1920,
      frameHeight: 1080,
    );
    h.expectClose(plan.corrections[45].dx, 0, 0.5);
  });

  h.test('stabilization: strength 0 is a no-op with warning', () {
    final plan = planStabilization(
      motions: jitterMotions(),
      frameWidth: 1280,
      frameHeight: 720,
      settings: const StabilizationSettings(strength: 0),
    );
    h.expectClose(plan.maxCorrectionPx, 0, 1e-12);
    h.expectClose(plan.requiredZoom, 1, 1e-12);
    h.expectTrue(plan.warnings.any((w) => w.contains('no-op')));
  });

  h.test('stabilization: zoom cap yields residual-border warning', () {
    final plan = planStabilization(
      motions: jitterMotions(amplitude: 120),
      frameWidth: 1280,
      frameHeight: 720,
      settings: const StabilizationSettings(maxZoom: 1.05),
    );
    h.expectTrue(plan.requiredZoom > 1.05);
    h.expectClose(plan.appliedZoom, 1.05, 1e-12);
    h.expectTrue(plan.hasResidualBorder);
    h.expectTrue(plan.warnings.any((w) => w.contains('zoom cap')));
    // Crop origin always clamped inside the frame.
    for (final c in plan.corrections) {
      final origin = plan.cropOriginFor(c);
      h.expectTrue(origin.x >= 0 && origin.x <= 1280 - plan.cropWidth);
      h.expectTrue(origin.y >= 0 && origin.y <= 720 - plan.cropHeight);
    }
  });

  h.test('stabilization: rotation compensation + filter chain', () {
    final motions = [
      for (var i = 0; i < 61; i++)
        FrameMotion(
          time: Duration(microseconds: (i * 1000000 / 30).round()),
          dRotationRad: i == 0 ? 0 : (i.isOdd ? 0.01 : -0.01),
        ),
    ];
    final plan = planStabilization(
      motions: motions,
      frameWidth: 1920,
      frameHeight: 1080,
    );
    h.expectTrue(
      plan.corrections.any((c) => c.rotationRad.abs() > 0.001),
    );
    final chain = plan.ffmpegFilterChain();
    h.expectTrue(chain.startsWith('rotate=angle='));
    h.expectTrue(chain.contains('crop=${plan.cropWidth}:${plan.cropHeight}'));
    h.expectTrue(chain.contains('scale=1920:1080'));
    h.expectFalse(chain.contains('vidstab'));
  });

  h.test('stabilization: validation rejects bad input', () {
    h.expectThrows<ArgumentError>(
      () => planStabilization(
        motions: const [],
        frameWidth: 1920,
        frameHeight: 1080,
      ),
    );
    h.expectThrows<ArgumentError>(
      () => planStabilization(
        motions: jitterMotions(),
        frameWidth: 1920,
        frameHeight: 1080,
        settings: const StabilizationSettings(strength: 2),
      ),
    );
    h.expectThrows<ArgumentError>(
      () => planStabilization(
        motions: const [
          FrameMotion(time: Duration(seconds: 1)),
          FrameMotion(time: Duration(seconds: 1)),
        ],
        frameWidth: 1920,
        frameHeight: 1080,
      ),
    );
  });

  h.test('deshake: filter string, presets, validation, no vidstab', () {
    h.expectEq(
      const DeshakeSettings().ffmpegFilter(),
      'deshake=rx=16:ry=16:edge=mirror:blocksize=8:contrast=125:'
      'search=exhaustive',
    );
    h.expectTrue(
      DeshakeSettings.strong.ffmpegFilter().contains('rx=32'),
    );
    h.expectTrue(
      const DeshakeSettings(
        searchRect: (x: 10, y: 20, w: 300, h: 200),
      ).ffmpegFilter().contains('x=10:y=20:w=300:h=200'),
    );
    h.expectThrows<ArgumentError>(
      () => const DeshakeSettings(edgeFill: EdgeFill.cropZoom).ffmpegFilter(),
      'crop/zoom',
    );
    h.expectThrows<ArgumentError>(
      () => const DeshakeSettings(searchRadiusX: 65).ffmpegFilter(),
    );
    // Real FFmpeg deshake init rejects radii that are not
    // multiples of 16 (measured FFmpeg 9.1, N4d wiring).
    h.expectThrows<ArgumentError>(
      () => const DeshakeSettings(searchRadiusX: 8).ffmpegFilter(),
    );
    h.expectTrue(DeshakeSettings.light.searchRadiusX % 16 == 0);
    h.expectFalse(
      const DeshakeSettings().ffmpegFilter().contains('vidstab'),
    );
    h.expectTrue(DeshakeSettings.warnings.length >= 3);
  });

  h.test('deshake: JSON round-trip for .tongcut storage (N4d)', () {
    for (final preset in [
      DeshakeSettings.light,
      const DeshakeSettings(),
      DeshakeSettings.strong,
    ]) {
      h.expectEq(DeshakeSettings.fromJson(preset.toJson()), preset);
      h.expectEq(
        DeshakeSettings.fromJson(preset.toJson()).ffmpegFilter(),
        preset.ffmpegFilter(),
      );
    }
    h.expectThrows<FormatException>(
      () => DeshakeSettings.fromJson({'edgeFill': 'sparkle'}),
      'edgeFill',
    );
    h.expectThrows<FormatException>(
      () => DeshakeSettings.fromJson({'searchRadiusX': 999}),
    );
    h.expectThrows<FormatException>(
      () => DeshakeSettings.fromJson({'edgeFill': 'cropZoom'}),
    );
    h.expectThrows<FormatException>(
      () => DeshakeSettings.fromJson({'blockSize': 'big'}),
    );
  });

  h.test('ffmpeg expr: piecewise linear + decimation', () {
    h.expectEq(piecewiseLinearExpr(const [TimeValue(0, 5)]), '5');
    final expr = piecewiseLinearExpr(const [
      TimeValue(0, 0),
      TimeValue(1, 10),
      TimeValue(2, 10),
    ]);
    h.expectTrue(expr.startsWith('if(lt(t,1),'));
    h.expectTrue(expr.contains('10*(t-0)'));
    final many = [
      for (var i = 0; i < 1000; i++) TimeValue(i / 30, i.toDouble()),
    ];
    final decimated = decimateTimeValues(many, 240);
    h.expectEq(decimated.length, 240);
    h.expectEq(decimated.first.value, 0);
    h.expectEq(decimated.last.value, 999);
    h.expectEq(fmtNum(-0.0), '0');
    h.expectEq(fmtNum(1.5000001), '1.5');
  });

  h.test('stabilization: settings/motion JSON round-trip', () {
    const settings = StabilizationSettings(
      smoothingWindow: Duration(milliseconds: 750),
      strength: 0.8,
      maxZoom: 1.2,
      kernel: SmoothingKernel.movingAverage,
      edgeFill: EdgeFill.mirror,
    );
    final back = StabilizationSettings.fromJson(settings.toJson());
    h.expectEq(back.smoothingWindow, settings.smoothingWindow);
    h.expectEq(back.strength, 0.8);
    h.expectEq(back.kernel, SmoothingKernel.movingAverage);
    h.expectEq(back.edgeFill, EdgeFill.mirror);

    const motion = FrameMotion(
      time: Duration(milliseconds: 33),
      dx: 1.5,
      dy: -2,
      dRotationRad: 0.01,
    );
    final motionBack = FrameMotion.fromJson(motion.toJson());
    h.expectEq(motionBack.dx, 1.5);
    h.expectEq(motionBack.time, motion.time);
  });
}
