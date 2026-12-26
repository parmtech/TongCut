import 'package:tongcut_motion/tongcut_motion.dart';

import '../harness.dart';

void runTransitionSuite(Harness h) {
  h.test('preset library covers all seven kinds, unique ids', () {
    final kinds = transitionPresets.map((preset) => preset.kind).toSet();
    h.expectEq(kinds.length, TransitionKind.values.length);
    final ids = transitionPresets.map((preset) => preset.id).toSet();
    h.expectEq(ids.length, transitionPresets.length);
    for (final preset in transitionPresets) {
      final instance = preset.instantiate();
      h.expectEq(instance.presetId, preset.id);
      h.expectClose(instance.durationSeconds, preset.defaultDurationSeconds);
    }
    h.expectThrows<ArgumentError>(() => transitionPresetById('nope'));
  });

  h.test('xfade names map correctly per kind/direction', () {
    String? name(String id) => transitionPresetById(id).instantiate().xfadeName;
    h.expectEq(name('tong-fade'), 'fade');
    h.expectEq(name('dip-black'), 'fadeblack');
    h.expectEq(name('dip-white'), 'fadewhite');
    h.expectEq(name('tong-dissolve'), 'dissolve');
    h.expectEq(name('slide-left'), 'slideleft');
    h.expectEq(name('slide-down'), 'slidedown');
    h.expectEq(name('wipe-right'), 'wiperight');
    h.expectEq(name('wipe-up'), 'wipeup');
    h.expectEq(name('zoom-in'), 'zoomin');
    h.expectEq(name('blur-dissolve'), 'hblur');
    // Honest gaps: xfade has no spin and no zoom-out.
    h.expectEq(name('zoom-out'), null);
    h.expectEq(name('spin-clockwise'), null);
    h.expectEq(name('spin-counter'), null);
  });

  h.test('instance validation: direction/kind combos and ranges', () {
    h.expectThrows<ArgumentError>(
      () => TransitionInstance(
        kind: TransitionKind.fade,
        durationSeconds: 0.5,
        direction: TransitionDirection.left,
      ),
    );
    h.expectThrows<ArgumentError>(
      () =>
          TransitionInstance(kind: TransitionKind.slide, durationSeconds: 0.5),
    );
    h.expectThrows<ArgumentError>(
      () => TransitionInstance(kind: TransitionKind.fade, durationSeconds: 0),
    );
    h.expectThrows<ArgumentError>(
      () => TransitionInstance(kind: TransitionKind.fade, durationSeconds: 11),
    );
    h.expectThrows<ArgumentError>(
      () => TransitionInstance(
        kind: TransitionKind.fade,
        durationSeconds: 0.5,
        softness: 2,
      ),
    );
    h.expectThrows<ArgumentError>(
      () => TransitionInstance(
        kind: TransitionKind.wipe,
        durationSeconds: 0.5,
        direction: TransitionDirection.left,
        fadeThrough: FadeThrough.black,
      ),
    );
  });

  h.test('progressAt eases and clamps', () {
    final instance = TransitionInstance(
      kind: TransitionKind.fade,
      durationSeconds: 2,
      easing: CubicBezierEasing.easeInOut,
    );
    h.expectClose(instance.progressAt(0), 0);
    h.expectClose(instance.progressAt(1), 0.5, 1e-7);
    h.expectClose(instance.progressAt(2), 1);
    h.expectClose(instance.progressAt(99), 1);
    h.expectClose(instance.progressAt(-1), 0);
  });

  h.test('transition JSON round-trip', () {
    final instance = transitionPresetById('wipe-left')
        .instantiate(durationSeconds: 1.25)
        .copyWith(audioCurve: AudioFadeCurve.qsin);
    h.expectEq(TransitionInstance.fromJson(instance.toJson()), instance);
    h.expectThrows<FormatException>(
      () => TransitionInstance.fromJson(<String, Object?>{
        'kind': 'bogus',
        'durationSeconds': 1,
      }),
    );
  });

  h.test('buildXfadeFilter exact string', () {
    final plan = buildXfadeFilter(
      firstLabel: '0:v',
      secondLabel: '1:v',
      outputLabel: 'vout',
      transition: transitionPresetById('tong-fade').instantiate(),
      offsetSeconds: 1.5,
      firstClipDurationSeconds: 2,
    );
    h.expectEq(
      plan.filterComplex,
      '[0:v][1:v]xfade=transition=fade:duration=0.5:offset=1.5[vout]',
    );
    h.expectTrue(plan.isExact);
    h.expectClose(plan.totalDurationSeconds, 2);
  });

  h.test('buildXfadeFilter validates offset, fit and labels', () {
    final fade = transitionPresetById('tong-fade').instantiate();
    h.expectThrows<ArgumentError>(
      () => buildXfadeFilter(
        firstLabel: '0:v',
        secondLabel: '1:v',
        outputLabel: 'vout',
        transition: fade,
        offsetSeconds: -0.1,
      ),
    );
    h.expectThrows<ArgumentError>(
      () => buildXfadeFilter(
        firstLabel: '0:v',
        secondLabel: '1:v',
        outputLabel: 'vout',
        transition: fade,
        offsetSeconds: 1.8,
        firstClipDurationSeconds: 2,
      ),
      'only 2',
    );
    h.expectThrows<ArgumentError>(
      () => buildXfadeFilter(
        firstLabel: '0:v];evil',
        secondLabel: '1:v',
        outputLabel: 'vout',
        transition: fade,
        offsetSeconds: 0,
      ),
    );
  });

  h.test('spin/zoom-out: UnsupportedError unless fallback allowed', () {
    final spin = transitionPresetById('spin-clockwise').instantiate();
    h.expectThrows<UnsupportedError>(
      () => buildXfadeFilter(
        firstLabel: '0:v',
        secondLabel: '1:v',
        outputLabel: 'vout',
        transition: spin,
        offsetSeconds: 1,
      ),
      'no FFmpeg xfade equivalent',
    );
    final plan = buildXfadeFilter(
      firstLabel: '0:v',
      secondLabel: '1:v',
      outputLabel: 'vout',
      transition: spin,
      offsetSeconds: 1,
      allowFallback: true,
    );
    h.expectTrue(plan.filterComplex.contains('transition=dissolve'));
    h.expectTrue(plan.warnings.any((w) => w.contains('preview and export')));
    final zoomOut = buildXfadeFilter(
      firstLabel: '0:v',
      secondLabel: '1:v',
      outputLabel: 'vout',
      transition: transitionPresetById('zoom-out').instantiate(),
      offsetSeconds: 1,
      allowFallback: true,
    );
    h.expectTrue(zoomOut.filterComplex.contains('transition=fade'));
  });

  h.test('preview-only params become warnings, not silence', () {
    final plan = buildXfadeFilter(
      firstLabel: '0:v',
      secondLabel: '1:v',
      outputLabel: 'vout',
      transition: transitionPresetById('wipe-left').instantiate(),
      offsetSeconds: 1,
    );
    h.expectTrue(plan.warnings.any((w) => w.contains('softness')));
    final blur = buildXfadeFilter(
      firstLabel: '0:v',
      secondLabel: '1:v',
      outputLabel: 'vout',
      transition: transitionPresetById('blur-dissolve').instantiate(),
      offsetSeconds: 1,
    );
    h.expectTrue(blur.warnings.any((w) => w.contains('intensity')));
    final slide = buildXfadeFilter(
      firstLabel: '0:v',
      secondLabel: '1:v',
      outputLabel: 'vout',
      transition: transitionPresetById('slide-left').instantiate(),
      offsetSeconds: 1,
    );
    h.expectTrue(slide.warnings.any((w) => w.contains('easing')));
  });

  h.test('buildAcrossfadeFilter exact string and validation', () {
    h.expectEq(
      buildAcrossfadeFilter(
        firstLabel: '0:a',
        secondLabel: '1:a',
        outputLabel: 'aout',
        durationSeconds: 0.5,
        curve: AudioFadeCurve.qsin,
      ),
      '[0:a][1:a]acrossfade=d=0.5:c1=qsin:c2=qsin[aout]',
    );
    h.expectThrows<ArgumentError>(
      () => buildAcrossfadeFilter(
        firstLabel: '0:a',
        secondLabel: '1:a',
        outputLabel: 'aout',
        durationSeconds: 0,
      ),
    );
  });

  h.test('chain of 3 clips: offsets, total, labels', () {
    final plan = planTransitionChain(
      clipDurationsSeconds: <double>[4, 3, 5],
      transitions: <TransitionInstance>[
        transitionPresetById('tong-fade').instantiate(), // 0.5s
        transitionPresetById('tong-dissolve').instantiate(), // 0.7s
      ],
    );
    // offsets: 4-0.5=3.5; accumulated 4+3-0.5=6.5, 6.5-0.7=5.8.
    h.expectClose(plan.offsetsSeconds[0], 3.5, 1e-12);
    h.expectClose(plan.offsetsSeconds[1], 5.8, 1e-12);
    h.expectClose(plan.totalDurationSeconds, 12 - 1.2, 1e-12);
    h.expectTrue(plan.filterComplex.contains('[0:v][1:v]xfade'));
    h.expectTrue(plan.filterComplex.contains('[vx1][2:v]xfade'));
    h.expectTrue(plan.filterComplex.contains('[vout]'));
    h.expectTrue(plan.filterComplex.contains('acrossfade'));
    h.expectTrue(plan.filterComplex.contains('[aout]'));
    h.expectTrue(plan.isExact);
  });

  h.test('chain without audio omits acrossfade', () {
    final plan = planTransitionChain(
      clipDurationsSeconds: <double>[2, 2],
      transitions: <TransitionInstance>[
        transitionPresetById('tong-fade').instantiate(),
      ],
      includeAudio: false,
    );
    h.expectFalse(plan.filterComplex.contains('acrossfade'));
    h.expectClose(plan.totalDurationSeconds, 3.5);
  });

  h.test('chain audio-crossfade off warns about drift, uses concat', () {
    final plan = planTransitionChain(
      clipDurationsSeconds: <double>[2, 2],
      transitions: <TransitionInstance>[
        transitionPresetById('tong-fade')
            .instantiate()
            .copyWith(audioCrossfade: false),
      ],
    );
    h.expectTrue(plan.filterComplex.contains('concat=n=2:v=0:a=1'));
    h.expectTrue(plan.warnings.any((w) => w.contains('drift')));
  });

  h.test('chain validation: counts and over-long transitions', () {
    final fade = transitionPresetById('tong-fade').instantiate();
    h.expectThrows<ArgumentError>(
      () => planTransitionChain(
        clipDurationsSeconds: <double>[2],
        transitions: const <TransitionInstance>[],
      ),
    );
    h.expectThrows<ArgumentError>(
      () => planTransitionChain(
        clipDurationsSeconds: <double>[2, 2, 2],
        transitions: <TransitionInstance>[fade],
      ),
    );
    h.expectThrows<ArgumentError>(
      () => planTransitionChain(
        clipDurationsSeconds: <double>[2, 0.4],
        transitions: <TransitionInstance>[fade],
      ),
      'longer than',
    );
  });

  h.test('formatFfmpegSeconds trims and rejects negatives', () {
    h.expectEq(formatFfmpegSeconds(0), '0');
    h.expectEq(formatFfmpegSeconds(1.5), '1.5');
    h.expectEq(formatFfmpegSeconds(0.25), '0.25');
    h.expectEq(formatFfmpegSeconds(2), '2');
    h.expectEq(formatFfmpegSeconds(1 / 3), '0.333333');
    h.expectThrows<ArgumentError>(() => formatFfmpegSeconds(-1));
  });

  h.test('xfadeOverride: allowlisted pack primitive, JSON round-trip', () {
    final instance = TransitionInstance(
      kind: TransitionKind.dissolve,
      durationSeconds: 0.6,
      presetId: 'pack-circle-open',
      xfadeOverride: 'circleopen',
    );
    h.expectEq(instance.xfadeName, 'circleopen');
    h.expectTrue(instance.hasDirectXfade);
    final restored = TransitionInstance.fromJson(instance.toJson());
    h.expectEq(restored, instance);
    h.expectEq(restored.hashCode, instance.hashCode);
    h.expectEq(
      instance.copyWith(durationSeconds: 0.4).xfadeOverride,
      'circleopen',
    );
    h.expectThrows<ArgumentError>(
      () => TransitionInstance(
        kind: TransitionKind.dissolve,
        durationSeconds: 0.5,
        xfadeOverride: 'not-a-primitive;rm',
      ),
    );
  });
}
