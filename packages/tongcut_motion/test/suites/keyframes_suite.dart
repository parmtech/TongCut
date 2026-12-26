import 'package:tongcut_motion/tongcut_motion.dart';

import '../harness.dart';

void runKeyframesSuite(Harness h) {
  h.test('bezier linear is identity', () {
    for (final x in <double>[0, 0.13, 0.5, 0.87, 1]) {
      h.expectClose(CubicBezierEasing.linear.evaluate(x), x, 1e-12);
      h.expectClose(CubicBezierEasing.linear.derivative(x), 1, 1e-9);
    }
  });

  h.test('bezier endpoints exact and input clamped', () {
    h.expectClose(CubicBezierEasing.easeInOut.evaluate(0), 0);
    h.expectClose(CubicBezierEasing.easeInOut.evaluate(1), 1);
    h.expectClose(CubicBezierEasing.easeInOut.evaluate(-2), 0);
    h.expectClose(CubicBezierEasing.easeInOut.evaluate(3), 1);
  });

  h.test('easeInOut symmetric: midpoint 0.5, mirror property', () {
    const easing = CubicBezierEasing.easeInOut;
    h.expectClose(easing.evaluate(0.5), 0.5, 1e-7);
    for (final x in <double>[0.1, 0.3, 0.7, 0.9]) {
      h.expectClose(
        easing.evaluate(x) + easing.evaluate(1 - x),
        1,
        1e-6,
        'mirror at $x',
      );
    }
  });

  h.test('easeIn starts slow, easeOut starts fast', () {
    h.expectTrue(CubicBezierEasing.easeIn.evaluate(0.25) < 0.25);
    h.expectTrue(CubicBezierEasing.easeOut.evaluate(0.25) > 0.25);
    h.expectTrue(
      CubicBezierEasing.easeIn.derivative(0) <
          CubicBezierEasing.easeIn.derivative(1),
    );
  });

  h.test('bezier solver inverts x(t) for steep/flat curves', () {
    // Near-vertical and near-horizontal tangents stress Newton fallback.
    final curves = <CubicBezierEasing>[
      CubicBezierEasing.checked(0, 0.9, 0, 0.1),
      CubicBezierEasing.checked(1, 0, 1, 1),
      CubicBezierEasing.checked(0.9, 0, 0.1, 1),
      CubicBezierEasing.easeOutBack,
    ];
    for (final curve in curves) {
      var previous = -10.0;
      for (var i = 0; i <= 20; i++) {
        final y = curve.evaluate(i / 20);
        h.expectTrue(y.isFinite, '$curve at ${i / 20}');
        previous = y;
      }
      h.expectClose(previous, 1, 1e-9);
    }
  });

  h.test('overshoot curves exceed [0,1] mid-flight only', () {
    var maxY = 0.0;
    for (var i = 0; i <= 100; i++) {
      final y = CubicBezierEasing.easeOutBack.evaluate(i / 100);
      if (y > maxY) maxY = y;
    }
    h.expectTrue(maxY > 1.05, 'easeOutBack overshoots: $maxY');
    h.expectClose(CubicBezierEasing.easeOutBack.evaluate(1), 1);
  });

  h.test('bezier validation and JSON round-trip', () {
    h.expectThrows<ArgumentError>(
      () => CubicBezierEasing.checked(-0.1, 0, 1, 1),
    );
    h.expectThrows<ArgumentError>(
      () => CubicBezierEasing.checked(0, 0, 1.2, 1),
    );
    h.expectThrows<ArgumentError>(
      () => CubicBezierEasing.checked(0, double.nan, 1, 1),
    );
    const easing = CubicBezierEasing(0.2, 0.7, 0.3, 1.4);
    h.expectEq(CubicBezierEasing.fromJson(easing.toJson()), easing);
    h.expectThrows<FormatException>(
      () => CubicBezierEasing.fromJson(<String, Object?>{'x1': 'a'}),
    );
  });

  h.test('linear keyframe track interpolates and clamps', () {
    final track = KeyframeTrack(<Keyframe>[
      const Keyframe(0, 0, interpolation: KeyframeInterpolation.linear),
      const Keyframe(2, 100, interpolation: KeyframeInterpolation.linear),
      const Keyframe(4, 100),
    ]);
    h.expectClose(track.evaluate(0), 0);
    h.expectClose(track.evaluate(1), 50, 1e-12);
    h.expectClose(track.evaluate(3), 100);
    h.expectClose(track.evaluate(-5), 0);
    h.expectClose(track.evaluate(99), 100);
    h.expectClose(track.evaluateDerivative(1), 50, 1e-9);
    h.expectClose(track.evaluateDerivative(3), 0, 1e-9);
    h.expectClose(track.evaluateDerivative(99), 0);
  });

  h.test('hold keyframes jump at next key', () {
    final track = KeyframeTrack(<Keyframe>[
      const Keyframe(0, 10, interpolation: KeyframeInterpolation.hold),
      const Keyframe(2, 20),
    ]);
    h.expectClose(track.evaluate(1.999), 10);
    h.expectClose(track.evaluate(2), 20);
    h.expectClose(track.evaluateDerivative(1), 0);
  });

  h.test('bezier keyframes ease the segment', () {
    final track = KeyframeTrack(<Keyframe>[
      const Keyframe(0, 0), // easeInOut by default
      const Keyframe(2, 100),
    ]);
    h.expectClose(track.evaluate(1), 50, 1e-6);
    h.expectTrue(track.evaluate(0.5) < 25, 'slow start');
    h.expectTrue(track.evaluate(1.5) > 75, 'fast finish into settle');
    h.expectTrue(track.evaluateDerivative(1) > 50, 'peak velocity mid');
  });

  h.test('segmentIndexAt and sample for graph drawing', () {
    final track = KeyframeTrack(<Keyframe>[
      const Keyframe(1, 0, interpolation: KeyframeInterpolation.linear),
      const Keyframe(3, 10, interpolation: KeyframeInterpolation.linear),
      const Keyframe(5, 0),
    ]);
    h.expectEq(track.segmentIndexAt(0.5), -1);
    h.expectEq(track.segmentIndexAt(1), 0);
    h.expectEq(track.segmentIndexAt(2.9), 0);
    h.expectEq(track.segmentIndexAt(3), 1);
    h.expectEq(track.segmentIndexAt(9), 2);
    final samples = track.sample(1, 3, 4);
    h.expectEq(samples.length, 5);
    h.expectClose(samples.first, 0);
    h.expectClose(samples[2], 5, 1e-12);
    h.expectClose(samples.last, 10);
    h.expectThrows<ArgumentError>(() => track.sample(3, 1, 4));
    h.expectThrows<ArgumentError>(() => track.sample(1, 3, 0));
  });

  h.test('track editing: insert, move, remove, guards', () {
    var track = KeyframeTrack(<Keyframe>[const Keyframe(0, 0)]);
    track = track.withKeyframe(const Keyframe(2, 50));
    track = track.withKeyframe(const Keyframe(2, 60)); // replace same time
    h.expectEq(track.keyframes.length, 2);
    h.expectClose(track.evaluate(2), 60);
    track = track.moveKeyframe(2, 4);
    h.expectClose(track.endTime, 4);
    h.expectThrows<ArgumentError>(() => track.moveKeyframe(9, 1));
    track = track.withoutKeyframe(4);
    h.expectThrows<ArgumentError>(() => track.withoutKeyframe(0));
    h.expectThrows<ArgumentError>(
      () =>
          KeyframeTrack(<Keyframe>[const Keyframe(1, 0), const Keyframe(1, 5)]),
      'duplicate',
    );
    h.expectThrows<ArgumentError>(() => KeyframeTrack(const <Keyframe>[]));
    h.expectThrows<ArgumentError>(() => Keyframe.checked(-1, 0));
  });

  h.test('keyframe JSON round-trip', () {
    final track = KeyframeTrack(<Keyframe>[
      const Keyframe(0, 0.2, easing: CubicBezierEasing.easeOutBack),
      const Keyframe(1.5, 1, interpolation: KeyframeInterpolation.hold),
    ]);
    h.expectEq(KeyframeTrack.fromJson(track.toJson()), track);
  });

  h.test('transform tracks bundle into TransformState', () {
    final tracks = TransformKeyframeTracks(
      offsetX: KeyframeTrack(<Keyframe>[
        const Keyframe(0, -1, interpolation: KeyframeInterpolation.linear),
        const Keyframe(2, 0),
      ]),
      opacity: KeyframeTrack(<Keyframe>[
        const Keyframe(0, 0, interpolation: KeyframeInterpolation.linear),
        const Keyframe(2, 1.4), // overshoot value must clamp
      ]),
    );
    final mid = tracks.evaluate(1);
    h.expectClose(mid.offsetX, -0.5, 1e-12);
    h.expectClose(mid.opacity, 0.7, 1e-12);
    h.expectClose(mid.scale, 1);
    h.expectClose(tracks.evaluate(2).opacity, 1);
    h.expectFalse(tracks.isEmpty);
    h.expectTrue(const TransformKeyframeTracks().isEmpty);
    h.expectEq(
      const TransformKeyframeTracks().evaluate(3),
      TransformState.identity,
    );
    h.expectEq(TransformKeyframeTracks.fromJson(tracks.toJson()), tracks);
  });

  h.test('TransformState lerp/compose/validation', () {
    const a = TransformState(offsetX: -1, opacity: 0, scale: 0.5);
    const b = TransformState(offsetX: 1, opacity: 1, scale: 1.5);
    final mid = a.lerp(b, 0.5);
    h.expectClose(mid.offsetX, 0);
    h.expectClose(mid.opacity, 0.5);
    h.expectClose(mid.scale, 1);
    final composed = const TransformState(
      offsetX: 0.2,
      opacity: 0.5,
    ).compose(const TransformState(offsetX: -0.2, opacity: 0.5, scale: 2));
    h.expectClose(composed.offsetX, 0);
    h.expectClose(composed.opacity, 0.25);
    h.expectClose(composed.scale, 2);
    h.expectThrows<ArgumentError>(() => TransformState.checked(opacity: 1.5));
    h.expectThrows<ArgumentError>(() => TransformState.checked(scale: 0));
    h.expectEq(TransformState.fromJson(b.toJson()), b);
  });

  h.test('polynomial easings match core formulas exactly (N4b)', () {
    KeyframeTrack make(KeyframeInterpolation interpolation) => KeyframeTrack([
          Keyframe(0, 0, interpolation: interpolation),
          const Keyframe(2, 10),
        ]);
    // easeIn: x^2; at t=1 progress 0.5 -> 0.25 -> 2.5
    h.expectClose(make(KeyframeInterpolation.easeIn).evaluate(1), 2.5);
    // easeOut: 1-(1-x)^2; progress 0.5 -> 0.75 -> 7.5
    h.expectClose(make(KeyframeInterpolation.easeOut).evaluate(1), 7.5);
    // easeInOut quadratic; progress 0.25 -> 0.125 -> 1.25
    h.expectClose(make(KeyframeInterpolation.easeInOut).evaluate(0.5), 1.25);
    h.expectClose(make(KeyframeInterpolation.easeInOut).evaluate(1), 5);
    // Derivatives.
    h.expectClose(make(KeyframeInterpolation.easeIn).evaluateDerivative(1), 5);
    h.expectClose(make(KeyframeInterpolation.easeOut).evaluateDerivative(1), 5);
    // JSON round-trip keeps the interpolation name.
    final restored =
        KeyframeTrack.fromJson(make(KeyframeInterpolation.easeInOut).toJson());
    h.expectEq(restored, make(KeyframeInterpolation.easeInOut));
  });
}
