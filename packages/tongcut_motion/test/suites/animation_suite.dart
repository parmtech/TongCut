import 'package:tongcut_motion/tongcut_motion.dart';

import '../harness.dart';

void runAnimationSuite(Harness h) {
  h.test('library: phases populated, unique ids, lookup errors', () {
    h.expectTrue(
      animationPresetsForPhase(AnimationPhase.inAnimation).length >= 8,
    );
    h.expectTrue(
      animationPresetsForPhase(AnimationPhase.outAnimation).length >= 6,
    );
    h.expectTrue(animationPresetsForPhase(AnimationPhase.combo).length >= 4);
    final ids = animationPresets.map((preset) => preset.id).toSet();
    h.expectEq(ids.length, animationPresets.length);
    h.expectThrows<ArgumentError>(() => animationPresetById('nope'));
  });

  h.test('every in-preset ends at identity, out starts at identity', () {
    for (final preset in animationPresets) {
      switch (preset.phase) {
        case AnimationPhase.inAnimation:
          h.expectEq(
            preset.evaluateProgress(1),
            TransformState.identity,
            preset.id,
          );
        case AnimationPhase.outAnimation:
          h.expectEq(
            preset.evaluateProgress(0),
            TransformState.identity,
            preset.id,
          );
        case AnimationPhase.combo:
          break;
      }
      // Whole sweep stays renderable.
      for (var i = 0; i <= 20; i++) {
        final state = preset.evaluateProgress(i / 20);
        h.expectTrue(state.opacity >= 0 && state.opacity <= 1, preset.id);
        h.expectTrue(state.scale > 0, preset.id);
        h.expectTrue(state.blurSigma >= 0, preset.id);
      }
    }
  });

  h.test('fade-in over clip time: window then rest', () {
    final preset = animationPresetById('fade-in');
    h.expectClose(preset.evaluate(0, 4).opacity, 0);
    h.expectClose(preset.evaluate(0.25, 4).opacity, 0.5, 1e-6);
    h.expectClose(preset.evaluate(0.5, 4).opacity, 1);
    h.expectClose(preset.evaluate(3.9, 4).opacity, 1);
  });

  h.test('fade-out: identity until window, gone at clip end', () {
    final preset = animationPresetById('fade-out');
    h.expectEq(preset.evaluate(0, 4), TransformState.identity);
    h.expectEq(preset.evaluate(3.5, 4), TransformState.identity);
    h.expectClose(preset.evaluate(3.75, 4).opacity, 0.5, 1e-6);
    h.expectClose(preset.evaluate(4, 4).opacity, 0);
  });

  h.test('slide/spin/zoom directions are as named', () {
    h.expectClose(
      animationPresetById('slide-in-left').evaluate(0, 4).offsetX,
      -1,
    );
    h.expectClose(
      animationPresetById('slide-out-right').evaluate(4, 4).offsetX,
      1,
    );
    h.expectClose(animationPresetById('slide-in-up').evaluate(0, 4).offsetY, 1);
    h.expectClose(
      animationPresetById('spin-in').evaluate(0, 4).rotationDegrees,
      -90,
    );
    h.expectTrue(animationPresetById('zoom-in-anim').evaluate(0, 4).scale < 1);
    h.expectTrue(animationPresetById('blur-in').evaluate(0, 4).blurSigma > 0);
    h.expectClose(animationPresetById('blur-in').evaluate(4, 4).blurSigma, 0);
  });

  h.test('pop-in overshoots scale; bounce-in touches down repeatedly', () {
    final pop = animationPresetById('pop-in');
    h.expectClose(pop.evaluateProgress(0.7).scale, 1.08, 1e-9);
    h.expectClose(pop.evaluateProgress(1).scale, 1);
    final bounce = animationPresetById('bounce-in');
    h.expectClose(bounce.evaluateProgress(0.45).offsetY, 0, 1e-12);
    h.expectTrue(bounce.evaluateProgress(0.65).offsetY < 0);
    h.expectClose(bounce.evaluateProgress(1).offsetY, 0);
  });

  h.test('combo spans whole clip regardless of duration override', () {
    final pulse = animationPresetById('combo-pulse');
    h.expectClose(pulse.evaluate(0, 8).scale, 1);
    h.expectClose(pulse.evaluate(2, 8).scale, 1.06, 1e-9);
    h.expectClose(pulse.evaluate(4, 8).scale, 1, 1e-9);
    h.expectClose(pulse.evaluate(2, 8, durationSeconds: 0.1).scale, 1.06, 1e-9);
    final drift = animationPresetById('combo-drift');
    h.expectTrue(drift.evaluate(0, 6).offsetX < 0);
    h.expectTrue(drift.evaluate(6, 6).offsetX > 0);
    h.expectTrue(drift.evaluate(6, 6).scale > drift.evaluate(0, 6).scale);
  });

  h.test('over-long in/out duration clamps to clip length', () {
    final fadeIn = animationPresetById('fade-in');
    // 10s animation on a 2s clip: halfway through clip = half faded.
    h.expectClose(
      fadeIn.evaluate(1, 2, durationSeconds: 10).opacity,
      0.5,
      1e-6,
    );
    final fadeOut = animationPresetById('fade-out');
    h.expectClose(
      fadeOut.evaluate(1, 2, durationSeconds: 10).opacity,
      0.5,
      1e-6,
    );
  });

  h.test('evaluateInOut composes and validates phases', () {
    final state = evaluateInOut(
      inPreset: animationPresetById('fade-in'),
      outPreset: animationPresetById('fade-out'),
      timeSeconds: 2,
      clipDurationSeconds: 4,
    );
    h.expectClose(state.opacity, 1, 1e-9);
    h.expectClose(
      evaluateInOut(
        inPreset: animationPresetById('fade-in'),
        outPreset: animationPresetById('fade-out'),
        timeSeconds: 0,
        clipDurationSeconds: 4,
      ).opacity,
      0,
    );
    // Overlapping windows on a short clip multiply opacity.
    final overlapped = evaluateInOut(
      inPreset: animationPresetById('fade-in'),
      outPreset: animationPresetById('fade-out'),
      inDurationSeconds: 2,
      outDurationSeconds: 2,
      timeSeconds: 1,
      clipDurationSeconds: 2,
    );
    h.expectClose(overlapped.opacity, 0.25, 1e-6);
    h.expectEq(
      evaluateInOut(timeSeconds: 1, clipDurationSeconds: 2),
      TransformState.identity,
    );
    h.expectThrows<ArgumentError>(
      () => evaluateInOut(
        inPreset: animationPresetById('fade-out'),
        timeSeconds: 0,
        clipDurationSeconds: 2,
      ),
    );
  });

  h.test('preset validation rejects bad stops/durations', () {
    h.expectThrows<ArgumentError>(
      () => AnimationPreset(
        id: 'x',
        name: 'X',
        phase: AnimationPhase.inAnimation,
        defaultDurationSeconds: 0.5,
        description: 'bad',
        stops: const <AnimationStop>[
          AnimationStop(0.2, TransformState.identity),
          AnimationStop(1, TransformState.identity),
        ],
      ),
    );
    h.expectThrows<ArgumentError>(
      () => animationPresetById('fade-in').evaluate(0, 0),
    );
    h.expectThrows<ArgumentError>(
      () => animationPresetById('fade-in').evaluate(0, 4, durationSeconds: -1),
    );
  });
}
