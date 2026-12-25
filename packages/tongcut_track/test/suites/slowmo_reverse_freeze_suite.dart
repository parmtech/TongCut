import 'package:tongcut_track/tongcut_track.dart';

import '../harness.dart';

void slowmoReverseFreezeSuite(Harness h) {
  h.test('slowmo: minterpolate filter strings per preset', () {
    h.expectEq(
      OpticalFlowSettings.balanced.frameRateConversionFilter(60),
      'minterpolate=fps=60:mi_mode=mci:mc_mode=obmc:me_mode=bilat:'
      'me=epzs:mb_size=16:search_param=32:vsbmc=0:scd=fdiff:'
      'scd_threshold=10',
    );
    final quality = OpticalFlowSettings.quality.frameRateConversionFilter(120);
    h.expectTrue(quality.contains('mc_mode=aobmc'));
    h.expectTrue(quality.contains('mb_size=8'));
    h.expectTrue(quality.contains('search_param=64'));
    // Blend mode omits motion-estimation options.
    final fast = OpticalFlowSettings.fast.frameRateConversionFilter(60);
    h.expectEq(
        fast,
        'minterpolate=fps=60:mi_mode=blend:scd=fdiff:'
        'scd_threshold=10');
    h.expectFalse(fast.contains('vidstab'));
  });

  h.test('slowmo: slow-motion chain + validation', () {
    h.expectEq(
      OpticalFlowSettings.balanced
          .slowMotionFilterChain(slowFactor: 4, outputFps: 30)
          .split(',')
          .first,
      'setpts=4*PTS',
    );
    h.expectThrows<ArgumentError>(
      () => OpticalFlowSettings.balanced
          .slowMotionFilterChain(slowFactor: 0.5, outputFps: 30),
    );
    h.expectThrows<ArgumentError>(
      () => const OpticalFlowSettings(macroblockSize: 32)
          .frameRateConversionFilter(60),
    );
    // Tail-pad wrapper (measured fix for minterpolate truncation).
    final padded = OpticalFlowSettings.balanced.frameRateConversionFilter(
      60,
      sourceFps: 15,
      clipDuration: const Duration(seconds: 2),
    );
    h.expectTrue(padded.startsWith('tpad=stop_mode=clone:stop_duration='));
    h.expectTrue(padded.contains(',trim=duration=2,setpts=PTS-STARTPTS'));
    final paddedSlow = OpticalFlowSettings.balanced.slowMotionFilterChain(
      slowFactor: 2,
      outputFps: 30,
      sourceFps: 30,
      clipDuration: const Duration(seconds: 1),
    );
    h.expectTrue(paddedSlow.contains('trim=duration=2'));
    h.expectThrows<ArgumentError>(
      () => OpticalFlowSettings.balanced
          .frameRateConversionFilter(60, sourceFps: 15),
    );
    h.expectTrue(OpticalFlowSettings.warnings.length >= 4);
    h.expectTrue(
      OpticalFlowSettings.warnings.any((w) => w.contains('never')),
    );
  });

  h.test('slowmo: cost estimate math + tiers', () {
    final estimate = estimateSlowMotionCost(
      clipDuration: const Duration(seconds: 10),
      sourceFps: 30,
      slowFactor: 4,
      outputFps: 30,
      frameWidth: 1920,
      frameHeight: 1080,
    );
    h.expectEq(estimate.inputFrames, 300);
    h.expectEq(estimate.outputFrames, 1200);
    h.expectEq(estimate.synthesizedFrames, 900);
    h.expectTrue(estimate.megapixelFrames > 1800);
    h.expectTrue(estimate.relativeCost > 0);

    final cheap = estimateSlowMotionCost(
      clipDuration: const Duration(seconds: 2),
      sourceFps: 30,
      slowFactor: 2,
      outputFps: 30,
      frameWidth: 640,
      frameHeight: 360,
      settings: OpticalFlowSettings.fast,
    );
    h.expectEq(cheap.tier, 'light');
    h.expectTrue(cheap.relativeCost < estimate.relativeCost);

    final heavy = estimateSlowMotionCost(
      clipDuration: const Duration(seconds: 30),
      sourceFps: 30,
      slowFactor: 8,
      outputFps: 60,
      frameWidth: 3840,
      frameHeight: 2160,
      settings: OpticalFlowSettings.quality,
    );
    h.expectEq(heavy.tier, 'very-heavy');
  });

  h.test('reverse: filters, graph, memory estimate', () {
    const settings = ReverseSettings();
    h.expectEq(settings.videoFilter, 'reverse');
    h.expectEq(settings.audioFilter, 'areverse');
    h.expectEq(
      settings.filterComplexGraph(hasAudio: true),
      '[0:v]reverse[vout];[0:a]areverse[aout]',
    );
    h.expectEq(
      const ReverseSettings(reverseAudio: false)
          .filterComplexGraph(hasAudio: true),
      '[0:v]reverse[vout]',
    );
    h.expectEq(
      settings.filterComplexGraph(hasAudio: true, audioInput: 1),
      '[0:v]reverse[vout];[1:a]areverse[aout]',
    );
    // 10s of 1080p30 yuv420p = 300 * 1920*1080*1.5 bytes.
    h.expectEq(
      ReverseSettings.estimateReverseMemoryBytes(
        duration: const Duration(seconds: 10),
        fps: 30,
        frameWidth: 1920,
        frameHeight: 1080,
      ),
      933120000,
    );
  });

  h.test('reverse: chunk plan is output-ordered and bounded', () {
    const settings = ReverseSettings(
      maxChunkDuration: Duration(seconds: 30),
    );
    final plan = settings.chunkPlan(duration: const Duration(seconds: 75));
    h.expectEq(plan.length, 3);
    // Output order: last source chunk first.
    h.expectEq(plan[0].start, const Duration(seconds: 45));
    h.expectEq(plan[0].end, const Duration(seconds: 75));
    h.expectEq(plan[2].start, Duration.zero);
    h.expectEq(plan[2].end, const Duration(seconds: 15));

    // Memory budget can force smaller chunks than the time cap.
    final byMemory = settings.chunkPlan(
      duration: const Duration(seconds: 20),
      fps: 30,
      frameWidth: 1920,
      frameHeight: 1080,
      maxMemoryBytes: 100 * 1024 * 1024,
    );
    h.expectTrue(byMemory.length > 1);
    for (final chunk in byMemory) {
      final bytes = ReverseSettings.estimateReverseMemoryBytes(
        duration: chunk.end - chunk.start,
        fps: 30,
        frameWidth: 1920,
        frameHeight: 1080,
      );
      h.expectTrue(bytes <= 100 * 1024 * 1024 + 1920 * 1080 * 2);
    }
    h.expectThrows<ArgumentError>(
      () => settings.chunkPlan(
        duration: const Duration(seconds: 5),
        maxMemoryBytes: 1000,
      ),
    );
  });

  h.test('freeze: graph, frame math, variants, validation', () {
    const freeze = FreezeSettings(
      at: Duration(seconds: 2),
      holdDuration: Duration(seconds: 1),
      fps: 30,
    );
    h.expectEq(freeze.frameIndex, 60);
    h.expectEq(freeze.holdFrames, 30);
    final graph = freeze.filterComplexGraph(
      clipDuration: const Duration(seconds: 5),
    );
    h.expectTrue(graph.contains('split=3'));
    h.expectTrue(graph.contains('loop=loop=30:size=1:start=0'));
    h.expectTrue(graph.contains('concat=n=3:v=1:a=0[vout]'));
    h.expectFalse(graph.contains('vidstab'));

    h.expectEq(
      FreezeSettings.freezeFramesFilter(
        firstFrame: 60,
        lastFrame: 89,
        replaceFrame: 60,
      ),
      'freezeframes=first=60:last=89:replace=60',
    );
    h.expectEq(
      freeze.tpadFilter(atEnd: true),
      'tpad=stop_mode=clone:stop_duration=1',
    );
    h.expectEq(
      freeze.tpadFilter(atEnd: false),
      'tpad=start_mode=clone:start_duration=1',
    );
    h.expectThrows<ArgumentError>(
      () => freeze.filterComplexGraph(
        clipDuration: const Duration(seconds: 2),
      ),
    );
    h.expectThrows<ArgumentError>(
      () => FreezeSettings.freezeFramesFilter(
        firstFrame: 10,
        lastFrame: 5,
        replaceFrame: 0,
      ),
    );
  });
}
