import 'dart:math' as math;

import 'package:tongcut_motion/tongcut_motion.dart';

import '../harness.dart';

void runSpeedSuite(Harness h) {
  h.test('constant speed: timeline duration scales exactly', () {
    h.expectClose(SpeedCurve.constant(2).timelineDuration(10), 5, 1e-9);
    h.expectClose(SpeedCurve.constant(0.5).timelineDuration(10), 20, 1e-9);
    h.expectClose(SpeedCurve.constant(1).timelineDuration(7.3), 7.3, 1e-9);
    h.expectClose(SpeedCurve.constant(100).timelineDuration(10), 0.1, 1e-9);
    h.expectClose(SpeedCurve.constant(0.1).timelineDuration(10), 100, 1e-7);
  });

  h.test('constant speed: source<->timeline mapping', () {
    final curve = SpeedCurve.constant(2);
    h.expectClose(curve.sourceToTimeline(4, 10), 2, 1e-9);
    h.expectClose(curve.timelineToSource(2, 10), 4, 1e-7);
    h.expectClose(curve.speedAt(0.37), 2);
    h.expectClose(curve.averageSpeed(10), 2, 1e-9);
    h.expectTrue(curve.isConstant);
  });

  h.test('linear ramp 1x->3x matches analytic integral (ln3/2)', () {
    // v(u)=1+2u; integral_0^1 du/(1+2u) = ln(3)/2.
    final curve = SpeedCurve(const <SpeedPoint>[
      SpeedPoint(0, 1),
      SpeedPoint(1, 3),
    ], interpolation: SpeedInterpolation.linear);
    h.expectClose(curve.timelineDuration(10), 10 * math.log(3) / 2, 1e-7);
    h.expectClose(curve.speedAt(0.5), 2, 1e-12);
    // Half the source: integral_0^0.5 = ln(2)/2.
    h.expectClose(curve.sourceToTimeline(5, 10), 10 * math.log(2) / 2, 1e-7);
  });

  h.test('smooth interpolation: endpoints, midpoint, monotonic', () {
    final curve = SpeedCurve(const <SpeedPoint>[
      SpeedPoint(0, 0.5),
      SpeedPoint(1, 2.5),
    ]);
    h.expectClose(curve.speedAt(0), 0.5);
    h.expectClose(curve.speedAt(1), 2.5);
    h.expectClose(curve.speedAt(0.5), 1.5, 1e-12);
    var previous = 0.0;
    for (var i = 0; i <= 20; i++) {
      final speed = curve.speedAt(i / 20);
      h.expectTrue(speed >= previous, 'monotonic at ${i / 20}');
      h.expectTrue(speed >= 0.5 && speed <= 2.5, 'no overshoot');
      previous = speed;
    }
  });

  h.test('round-trip source->timeline->source on hero-middle preset', () {
    final curve = speedCurvePresetById('hero-middle').curve;
    for (final source in <double>[0, 0.7, 3.3, 5, 6.1, 9.9, 10]) {
      final timeline = curve.sourceToTimeline(source, 10);
      h.expectClose(
        curve.timelineToSource(timeline, 10),
        source,
        1e-6,
        'round trip at $source',
      );
    }
  });

  h.test('mapping is strictly increasing and clamps outside clip', () {
    final curve = speedCurvePresetById('pulse').curve;
    var previous = -1.0;
    for (var i = 0; i <= 20; i++) {
      final mapped = curve.sourceToTimeline(i * 0.5, 10);
      h.expectTrue(mapped > previous, 'increasing at ${i * 0.5}');
      previous = mapped;
    }
    h.expectClose(curve.sourceToTimeline(-5, 10), 0);
    h.expectClose(
      curve.sourceToTimeline(99, 10),
      curve.timelineDuration(10),
      1e-9,
    );
    h.expectClose(curve.timelineToSource(-1, 10), 0);
    h.expectClose(curve.timelineToSource(9999, 10), 10);
  });

  h.test('slow middle stretches timeline, fast ends compress', () {
    final hero = speedCurvePresetById('hero-middle').curve;
    // 10s source at mostly 2x with 0.25x middle: faster than realtime
    // overall but slower than constant 2x (5s).
    final duration = hero.timelineDuration(10);
    h.expectTrue(duration > 5 && duration < 10, 'duration $duration');
    h.expectClose(hero.speedAt(0.5), 0.25, 1e-12);
    h.expectTrue(hero.averageSpeed(10) > 1);
  });

  h.test('speedAtTimelineTime agrees with source-side speed', () {
    final curve = speedCurvePresetById('ramp-up').curve;
    final timeline = curve.sourceToTimeline(2.5, 10);
    h.expectClose(
      curve.speedAtTimelineTime(timeline, 10),
      curve.speedAtSourceTime(2.5, 10),
      1e-6,
    );
  });

  h.test('points need not cover [0,1]: flat hold outside', () {
    final curve = SpeedCurve(const <SpeedPoint>[
      SpeedPoint(0.25, 2),
      SpeedPoint(0.75, 2),
    ]);
    h.expectClose(curve.speedAt(0), 2);
    h.expectClose(curve.speedAt(1), 2);
    h.expectClose(curve.timelineDuration(8), 4, 1e-9);
  });

  h.test('unsorted input is sorted; duplicates rejected', () {
    final curve = SpeedCurve(const <SpeedPoint>[
      SpeedPoint(1, 3),
      SpeedPoint(0, 1),
    ]);
    h.expectClose(curve.points.first.position, 0);
    h.expectThrows<ArgumentError>(
      () => SpeedCurve(const <SpeedPoint>[
        SpeedPoint(0.5, 1),
        SpeedPoint(0.5, 2),
      ]),
      'duplicate',
    );
  });

  h.test('invalid points and durations throw', () {
    h.expectThrows<ArgumentError>(() => SpeedCurve(const <SpeedPoint>[]));
    h.expectThrows<ArgumentError>(
      () => SpeedCurve(const <SpeedPoint>[SpeedPoint(0, 0)]),
    );
    h.expectThrows<ArgumentError>(
      () => SpeedCurve(const <SpeedPoint>[SpeedPoint(0, 101)]),
    );
    h.expectThrows<ArgumentError>(
      () => SpeedCurve(const <SpeedPoint>[SpeedPoint(1.5, 1)]),
    );
    h.expectThrows<ArgumentError>(
      () => SpeedCurve.constant(1).timelineDuration(0),
    );
    h.expectThrows<ArgumentError>(
      () => SpeedCurve.constant(1).timelineDuration(double.nan),
    );
  });

  h.test('withPoint replaces same position; withoutPoint guards last', () {
    final curve = SpeedCurve.constant(1)
        .withPoint(const SpeedPoint(0.5, 0.25))
        .withPoint(const SpeedPoint(0.5, 4));
    h.expectEq(curve.points.length, 2);
    h.expectClose(curve.speedAt(0.5), 4);
    final trimmed = curve.withoutPoint(0.5);
    h.expectEq(trimmed.points.length, 1);
    h.expectThrows<ArgumentError>(() => trimmed.withoutPoint(0));
  });

  h.test('JSON round-trip preserves curve exactly', () {
    final curve = speedCurvePresetById('pulse').curve;
    final restored = SpeedCurve.fromJson(curve.toJson());
    h.expectEq(restored, curve);
    h.expectEq(restored.hashCode, curve.hashCode);
    h.expectThrows<FormatException>(
      () => SpeedCurve.fromJson(<String, Object?>{'points': 'nope'}),
    );
  });

  h.test('presets: unique ids, valid curves, lookup errors', () {
    final ids = speedCurvePresets.map((preset) => preset.id).toSet();
    h.expectEq(ids.length, speedCurvePresets.length);
    for (final preset in speedCurvePresets) {
      h.expectTrue(preset.curve.timelineDuration(10) > 0, preset.id);
    }
    h.expectThrows<ArgumentError>(() => speedCurvePresetById('nope'));
  });
}
