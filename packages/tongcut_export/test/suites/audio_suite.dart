import 'dart:math' as math;

import 'package:tongcut_export/tongcut_export.dart';

import '../harness.dart';

void runAudioSuite(Harness h) {
  h.test('dB <-> linear conversions', () {
    h.expectClose(dbToLinear(0), 1, 1e-9);
    h.expectClose(dbToLinear(6.0206), 2, 1e-3);
    h.expectClose(linearToDb(0.5), -6.0206, 1e-3);
    h.expectEq(linearToDb(0), double.negativeInfinity);
    h.expectClose(linearToDb(dbToLinear(-13.5)), -13.5, 1e-9);
    h.expectThrows<ArgumentError>(() => linearToDb(-1));
  });

  // --- Volume keyframes ---------------------------------------------------
  h.test('envelope: empty is unity, holds outside the range', () {
    h.expectEq(VolumeEnvelope(const []).evaluate(Duration.zero), 1);
    final env = VolumeEnvelope([
      VolumeKeyframe(time: const Duration(seconds: 1), gain: 0.5),
      VolumeKeyframe(time: const Duration(seconds: 3), gain: 1),
    ]);
    h.expectEq(env.evaluate(Duration.zero), 0.5);
    h.expectEq(env.evaluate(const Duration(seconds: 99)), 1);
    h.expectEq(env.evaluate(const Duration(seconds: 1)), 0.5);
    h.expectEq(env.evaluate(const Duration(seconds: 3)), 1);
  });

  h.test('envelope: linear / smooth / hold interpolation', () {
    List<VolumeKeyframe> kfs() => [
          VolumeKeyframe(time: Duration.zero, gain: 0),
          VolumeKeyframe(time: const Duration(seconds: 2), gain: 1),
        ];
    final linear = VolumeEnvelope(kfs());
    h.expectClose(linear.evaluate(const Duration(seconds: 1)), 0.5, 1e-9);
    h.expectClose(
        linear.evaluate(const Duration(milliseconds: 500)), 0.25, 1e-9);
    final smooth =
        VolumeEnvelope(kfs(), interpolation: KeyframeInterpolation.smooth);
    h.expectClose(smooth.evaluate(const Duration(seconds: 1)), 0.5, 1e-9);
    // Smoothstep at t=0.25 is 0.15625, below linear's 0.25.
    h.expectClose(
        smooth.evaluate(const Duration(milliseconds: 500)), 0.15625, 1e-9);
    final hold =
        VolumeEnvelope(kfs(), interpolation: KeyframeInterpolation.hold);
    h.expectEq(hold.evaluate(const Duration(milliseconds: 1999)), 0);
    h.expectEq(hold.evaluate(const Duration(seconds: 2)), 1);
  });

  h.test('envelope: unsorted input sorted, duplicates rejected', () {
    final env = VolumeEnvelope([
      VolumeKeyframe(time: const Duration(seconds: 2), gain: 1),
      VolumeKeyframe(time: Duration.zero, gain: 0),
    ]);
    h.expectEq(env.keyframes.first.time, Duration.zero);
    h.expectThrows<ArgumentError>(() => VolumeEnvelope([
          VolumeKeyframe(time: Duration.zero, gain: 0),
          VolumeKeyframe(time: Duration.zero, gain: 1),
        ]));
    h.expectThrows<ArgumentError>(
        () => VolumeKeyframe(time: Duration.zero, gain: 5));
    h.expectThrows<ArgumentError>(
        () => VolumeKeyframe(time: const Duration(seconds: -1), gain: 1));
  });

  h.test('envelope ffmpeg expression escapes commas', () {
    final env = VolumeEnvelope([
      VolumeKeyframe(time: Duration.zero, gain: 0),
      VolumeKeyframe(time: const Duration(seconds: 2), gain: 1),
    ]);
    final filter = env.toFfmpegFilter();
    h.expectContains(filter, "volume='if(lt(t\\,0)");
    h.expectContains(filter, ':eval=frame');
    // No unescaped comma inside the quoted expression.
    final quoted = filter.split("'")[1];
    h.expectFalse(RegExp(r'(?<!\\),').hasMatch(quoted),
        'unescaped comma would split the filtergraph');
    h.expectEq(VolumeEnvelope(const []).toFfmpegFilter(), '');
    h.expectEq(
        VolumeEnvelope([VolumeKeyframe(time: Duration.zero, gain: 0.5)])
            .toFfmpegFilter(),
        'volume=0.5');
  });

  // --- Fades ----------------------------------------------------------------
  h.test('fade curves hit 0 and 1, equal-power midpoint', () {
    for (final curve in FadeCurve.values) {
      h.expectClose(curve.gainAt(0), 0, 1e-9, curve.name);
      h.expectClose(curve.gainAt(1), 1, 1e-9, curve.name);
      h.expectClose(curve.gainAt(-1), 0, 1e-9, 'clamped');
      h.expectClose(curve.gainAt(2), 1, 1e-9, 'clamped');
    }
    h.expectClose(
        FadeCurve.equalPower.gainAt(0.5), math.sin(math.pi / 4), 1e-9);
    h.expectClose(FadeCurve.linear.gainAt(0.3), 0.3, 1e-9);
    // Equal-power in+out at the same progress sum of squares = 1.
    final g = FadeCurve.equalPower.gainAt(0.4);
    final gOut = FadeCurve.equalPower.gainAt(0.6);
    h.expectClose(g * g + gOut * gOut, 1, 1e-9);
  });

  h.test('FadeSpec gainAt: in, middle, out, outside, overlap', () {
    final fade = FadeSpec(
      fadeIn: const Duration(seconds: 1),
      fadeOut: const Duration(seconds: 1),
      curve: FadeCurve.linear,
    );
    const clip = Duration(seconds: 4);
    h.expectClose(fade.gainAt(Duration.zero, clip), 0, 1e-9);
    h.expectClose(
        fade.gainAt(const Duration(milliseconds: 500), clip), 0.5, 1e-9);
    h.expectClose(fade.gainAt(const Duration(seconds: 2), clip), 1, 1e-9);
    h.expectClose(
        fade.gainAt(const Duration(milliseconds: 3500), clip), 0.5, 1e-9);
    h.expectClose(fade.gainAt(clip, clip), 0, 1e-9);
    h.expectEq(fade.gainAt(const Duration(seconds: 5), clip), 0);
    // Overlapping fades on a 1s clip: at midpoint both are 0.5 -> 0.25.
    h.expectClose(
        fade.gainAt(
            const Duration(milliseconds: 500), const Duration(seconds: 1)),
        0.25,
        1e-9);
    h.expectThrows<ArgumentError>(
        () => FadeSpec(fadeIn: const Duration(seconds: -1)));
  });

  h.test('FadeSpec ffmpeg filters place fade-out at clip end', () {
    final fade = FadeSpec(
      fadeIn: const Duration(milliseconds: 500),
      fadeOut: const Duration(seconds: 1),
      curve: FadeCurve.equalPower,
    );
    final filters = fade.toFfmpegFilters(const Duration(seconds: 4));
    h.expectEq(filters.length, 2);
    h.expectEq(filters[0], 'afade=t=in:st=0:d=0.5:curve=qsin');
    h.expectEq(filters[1], 'afade=t=out:st=3:d=1:curve=qsin');
    h.expectTrue(
        FadeSpec().toFfmpegFilters(const Duration(seconds: 4)).isEmpty);
    h.expectThrows<ArgumentError>(
        () => fade.toFfmpegFilters(const Duration(milliseconds: 500)));
  });

  // --- Ducking --------------------------------------------------------------
  h.test('ducking gain: below threshold 0, capped, ratio maths', () {
    final duck = DuckingSpec(thresholdDb: -24, maxReductionDb: 12, ratio: 4);
    h.expectEq(duck.gainDbForLevel(-30), 0);
    h.expectEq(duck.gainDbForLevel(-24), 0);
    // 8 dB over, ratio 4 -> reduction 8*3/4 = 6 dB.
    h.expectClose(duck.gainDbForLevel(-16), -6, 1e-9);
    // Far over -> capped at 12.
    h.expectClose(duck.gainDbForLevel(0), -12, 1e-9);
    h.expectClose(duck.gainLinearForLevel(-16), dbToLinear(-6), 1e-9);
    h.expectThrows<ArgumentError>(() => DuckingSpec(ratio: 0.5));
    h.expectThrows<ArgumentError>(() => DuckingSpec(thresholdDb: 3));
  });

  h.test('ducking smoothing: attack faster than release', () {
    final duck = DuckingSpec(
      attack: const Duration(milliseconds: 50),
      release: const Duration(milliseconds: 300),
    );
    const dt = Duration(milliseconds: 50);
    final attacking = duck.smoothGainDb(currentDb: 0, targetDb: -12, dt: dt);
    // 1-exp(-1) of the way.
    h.expectClose(attacking, -12 * (1 - math.exp(-1)), 1e-9);
    final releasing = duck.smoothGainDb(currentDb: -12, targetDb: 0, dt: dt);
    h.expectTrue(releasing < -9, 'release barely moves in 50ms');
    h.expectEq(
        DuckingSpec(attack: Duration.zero)
            .smoothGainDb(currentDb: 0, targetDb: -6, dt: dt),
        -6);
  });

  h.test('ducking ffmpeg sidechain filter', () {
    final filter = DuckingSpec().toFfmpegSidechainFilter();
    h.expectContains(filter, 'sidechaincompress=threshold=');
    h.expectContains(filter, ':ratio=4:attack=50:release=300');
  });

  // --- EQ -------------------------------------------------------------------
  h.test('EQ bands map to equalizer/lowshelf/highshelf', () {
    h.expectEq(EqBand(frequencyHz: 1000, gainDb: 3, q: 0.8).toFfmpegFilter(),
        'equalizer=f=1000:width_type=q:width=0.8:g=3');
    h.expectContains(
        EqBand(frequencyHz: 100, gainDb: -3, type: EqBandType.lowShelf)
            .toFfmpegFilter(),
        'lowshelf=f=100');
    h.expectContains(
        EqBand(frequencyHz: 8000, gainDb: 2, type: EqBandType.highShelf)
            .toFfmpegFilter(),
        'highshelf=f=8000');
    h.expectThrows<ArgumentError>(() => EqBand(frequencyHz: 10, gainDb: 3));
    h.expectThrows<ArgumentError>(() => EqBand(frequencyHz: 1000, gainDb: 30));
    h.expectThrows<ArgumentError>(
        () => EqBand(frequencyHz: 1000, gainDb: 3, q: 20));
    final presets = eqPresets();
    h.expectTrue(presets.containsKey('voiceClarity'));
    h.expectTrue(presets['flat']!.every((b) => b.isFlat));
  });

  // --- Loudness ---------------------------------------------------------------
  h.test('loudness gain and peak cap are honest', () {
    final target = LoudnessTarget.streaming; // -14 LUFS, -1 dBTP
    h.expectClose(
        target.gainDbFor(measuredLufs: -20, measuredTruePeakDbTp: -8), 6, 1e-9);
    h.expectFalse(
        target.isPeakCapped(measuredLufs: -20, measuredTruePeakDbTp: -8));
    // Quiet but peaky: naive +14 dB would breach -1 dBTP; cap at +0.5.
    h.expectClose(
        target.gainDbFor(measuredLufs: -28, measuredTruePeakDbTp: -1.5),
        0.5,
        1e-9);
    h.expectTrue(
        target.isPeakCapped(measuredLufs: -28, measuredTruePeakDbTp: -1.5));
    h.expectEq(target.toFfmpegFilter(), 'loudnorm=I=-14:TP=-1:LRA=11');
    h.expectEq(LoudnessTarget.podcast.integratedLufs, -16);
    h.expectEq(LoudnessTarget.broadcast.integratedLufs, -23);
    h.expectThrows<ArgumentError>(() => LoudnessTarget(integratedLufs: -2));
    h.expectThrows<ArgumentError>(
        () => LoudnessTarget(integratedLufs: -14, truePeakDbTp: 1));
  });

  // --- Voice + noise ------------------------------------------------------------
  h.test('voice pitch: ratio, filter chain, atempo chaining', () {
    final up = VoiceEffectParams(pitchSemitones: 12);
    h.expectClose(up.pitchRatio, 2, 1e-9);
    final filters = up.toFfmpegFilters();
    h.expectEq(filters[0], 'asetrate=96000');
    h.expectEq(filters[1], 'aresample=48000');
    h.expectEq(filters[2], 'atempo=0.5');
    final down = VoiceEffectParams(pitchSemitones: -12);
    h.expectClose(down.pitchRatio, 0.5, 1e-9);
    h.expectListContains(down.toFfmpegFilters(), 'atempo=2');
    h.expectTrue(VoiceEffectParams().isNone);
    h.expectTrue(VoiceEffectParams().toFfmpegFilters().isEmpty);
    h.expectThrows<ArgumentError>(() => VoiceEffectParams(pitchSemitones: 13));
  });

  h.test('voice echo filter and presets', () {
    final echo = VoiceEffectParams.hallEcho();
    h.expectEq(echo.toFfmpegFilters().single, 'aecho=0.8:0.9:180:0.45');
    h.expectTrue(VoiceEffectParams.chipmunk().pitchSemitones > 0);
    h.expectTrue(VoiceEffectParams.deepVoice().pitchSemitones < 0);
    h.expectThrows<ArgumentError>(
        () => VoiceEffectParams(echoDelay: const Duration(seconds: 3)));
  });

  h.test('noise reduction mapping and cap', () {
    final nr = NoiseReductionParams(strength: 0.5, highPassHz: 80);
    h.expectClose(nr.reductionDb, 12, 1e-9);
    h.expectEq(nr.toFfmpegFilters().join(','),
        'highpass=f=80,afftdn=nr=12:nf=-50:nt=white');
    h.expectClose(NoiseReductionParams(strength: 1).reductionDb, 24, 1e-9);
    h.expectTrue(NoiseReductionParams(strength: 0).isOff);
    h.expectTrue(NoiseReductionParams(strength: 0).toFfmpegFilters().isEmpty);
    h.expectThrows<ArgumentError>(() => NoiseReductionParams(strength: 1.5));
    h.expectThrows<ArgumentError>(
        () => NoiseReductionParams(noiseFloorDb: -10));
  });

  // --- Combined chain ---------------------------------------------------------
  h.test('AudioChain order, flat-band dropping, empty chain', () {
    h.expectTrue(AudioChain().isEmpty);
    h.expectEq(
        AudioChain().toFfmpegFilterChain(const Duration(seconds: 4)), '');
    final chain = AudioChain(
      noiseReduction: NoiseReductionParams(strength: 0.5),
      eqBands: [
        EqBand(frequencyHz: 100, gainDb: 0), // flat: dropped
        EqBand(frequencyHz: 3000, gainDb: 3),
      ],
      voiceEffect: VoiceEffectParams.hallEcho(),
      volume: VolumeEnvelope([VolumeKeyframe(time: Duration.zero, gain: 0.8)]),
      fade: FadeSpec(fadeIn: const Duration(milliseconds: 200)),
      loudness: LoudnessTarget.streaming,
    );
    final filter = chain.toFfmpegFilterChain(const Duration(seconds: 4));
    final order = [
      'afftdn',
      'equalizer=f=3000',
      'aecho',
      'volume=0.8',
      'afade=t=in',
      'loudnorm',
    ];
    var lastIndex = -1;
    for (final token in order) {
      final index = filter.indexOf(token);
      h.expectTrue(index > lastIndex, '$token in order: $filter');
      lastIndex = index;
    }
    h.expectFalse(filter.contains('equalizer=f=100'));
  });

  h.test('AudioChain preview gain = envelope x fades', () {
    final chain = AudioChain(
      volume: VolumeEnvelope([VolumeKeyframe(time: Duration.zero, gain: 0.5)]),
      fade:
          FadeSpec(fadeIn: const Duration(seconds: 1), curve: FadeCurve.linear),
    );
    h.expectClose(
        chain.gainAt(
            const Duration(milliseconds: 500), const Duration(seconds: 4)),
        0.25,
        1e-9);
    h.expectClose(
        chain.gainAt(const Duration(seconds: 2), const Duration(seconds: 4)),
        0.5,
        1e-9);
  });
}
