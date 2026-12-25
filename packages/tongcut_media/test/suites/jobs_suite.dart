/// Thumbnail/waveform/proxy job model + planner tests.
library;

import '../../lib/tongcut_media.dart';
import '../fixtures.dart';
import '../harness.dart';

/// Registers the jobs suite.
void registerJobsSuite(Harness h) {
  h.test('spec canonical strings are stable and distinct', () {
    h.expectEq(ThumbnailSpec().canonical, 'thumb:t=0ms:320x320:jpeg:q80');
    h.expectEq(
      ThumbnailSpec(time: const Duration(seconds: 2)).canonical,
      'thumb:t=2000ms:320x320:jpeg:q80',
    );
    h.expectEq(WaveformSpec().canonical, 'wave:100bps:mono');
    h.expectEq(ProxySpec().canonical, 'proxy:960:v2500k:a128k:h264');
    h.expectNotEq(
      ThumbnailSpec().canonical,
      ThumbnailSpec(maxWidth: 640).canonical,
    );
    // PNG quality does not affect output, so it must not affect identity.
    h.expectEq(
      ThumbnailSpec(format: ThumbnailFormat.png, quality: 10).canonical,
      ThumbnailSpec(format: ThumbnailFormat.png, quality: 99).canonical,
    );
  });

  h.test('spec validation rejects nonsense', () {
    h.expectThrows<ArgumentError>(
      () => ThumbnailSpec(time: const Duration(seconds: -1)),
    );
    h.expectThrows<ArgumentError>(() => ThumbnailSpec(quality: 0));
    h.expectThrows<ArgumentError>(() => WaveformSpec(bucketsPerSecond: 0));
    h.expectThrows<ArgumentError>(() => ProxySpec(maxLongSide: 961));
    h.expectThrows<ArgumentError>(() => ProxySpec(maxLongSide: 100));
  });

  h.test('proxy output size: downscale, portrait, never upscale, even', () {
    final spec = ProxySpec(maxLongSide: 960);
    h.expectEq(spec.outputSize(3840, 2160), (width: 960, height: 540));
    h.expectEq(spec.outputSize(1080, 1920), (width: 540, height: 960));
    h.expectEq(spec.outputSize(640, 360), (width: 640, height: 360));
    final odd = spec.outputSize(1919, 1079);
    h.expectTrue(odd.width.isEven && odd.height.isEven);
    h.expectThrows<ArgumentError>(() => spec.outputSize(0, 100));
  });

  h.test('waveform bucket count', () {
    h.expectEq(
      WaveformSpec().bucketCountFor(const Duration(seconds: 10)),
      1000,
    );
    h.expectEq(
      WaveformSpec(bucketsPerSecond: 50)
          .bucketCountFor(const Duration(milliseconds: 1500)),
      75,
    );
    h.expectEq(WaveformSpec().bucketCountFor(Duration.zero), 1);
  });

  h.test('job lifecycle: queue -> run -> progress -> succeed', () {
    var job = MediaJob.queued(
      id: 'job-1',
      assetId: 'media-1',
      spec: ThumbnailSpec(),
      createdAt: testNow,
    );
    h.expectEq(job.status, MediaJobStatus.queued);
    h.expectFalse(job.isTerminal);
    job = job.start(now: testNow);
    h.expectEq(job.attempts, 1);
    job = job.reportProgress(0.5, now: testNow);
    h.expectEq(job.progress, 0.5);
    job = job.succeed('/cache/thumb_x.jpg', now: testNow);
    h.expectEq(job.status, MediaJobStatus.succeeded);
    h.expectEq(job.progress, 1.0);
    h.expectTrue(job.isTerminal);
  });

  h.test('illegal transitions throw StateError', () {
    final queued = MediaJob.queued(
      id: 'job-2',
      assetId: 'media-1',
      spec: WaveformSpec(),
      createdAt: testNow,
    );
    h.expectThrows<StateError>(() => queued.succeed('/x', now: testNow));
    h.expectThrows<StateError>(() => queued.reportProgress(0.1, now: testNow));
    h.expectThrows<StateError>(() => queued.retry(now: testNow));

    final done = queued
        .start(now: testNow)
        .succeed('/cache/wave_x.peaks', now: testNow);
    h.expectThrows<StateError>(() => done.cancel(now: testNow));
    h.expectThrows<StateError>(() => done.start(now: testNow));
  });

  h.test('progress cannot go backwards or past 1', () {
    final running = MediaJob.queued(
      id: 'job-3',
      assetId: 'media-1',
      spec: ProxySpec(),
      createdAt: testNow,
    ).start(now: testNow).reportProgress(0.6, now: testNow);
    h.expectThrows<ArgumentError>(
      () => running.reportProgress(0.5, now: testNow),
    );
    h.expectThrows<ArgumentError>(
      () => running.reportProgress(1.5, now: testNow),
    );
  });

  h.test('fail needs a reason; retry requeues and clears it', () {
    final running = MediaJob.queued(
      id: 'job-4',
      assetId: 'media-1',
      spec: ProxySpec(),
      createdAt: testNow,
    ).start(now: testNow);
    h.expectThrows<ArgumentError>(() => running.fail('', now: testNow));
    final failed = running.fail('FFmpeg exited with code 1', now: testNow);
    h.expectEq(failed.errorMessage, 'FFmpeg exited with code 1');
    final retried = failed.retry(now: testNow);
    h.expectEq(retried.status, MediaJobStatus.queued);
    h.expectEq(retried.errorMessage, null);
    h.expectEq(retried.progress, 0.0);
    h.expectEq(retried.attempts, 1);
  });

  h.test('job JSON round-trips for every spec kind', () {
    for (final spec in [
      ThumbnailSpec(),
      WaveformSpec(stereo: true),
      ProxySpec(),
    ]) {
      final job = MediaJob.queued(
        id: 'job-${spec.kind.name}',
        assetId: 'media-1',
        spec: spec,
        priority: MediaJobPriority.low,
        createdAt: testNow,
      ).start(now: testNow).reportProgress(0.25, now: testNow);
      h.expectEq(MediaJob.fromJson(job.toJson()), job, spec.kind.name);
    }
    h.expectThrows<FormatException>(
      () => MediaJobSpec.fromJson({'kind': 'transcribe'}),
    );
  });

  h.test('planner: 1080p video gets thumbnail + waveform, no proxy', () {
    final jobs = MediaJobPlanner.planForAsset(videoAsset(), now: testNow);
    h.expectListEq(
      [for (final job in jobs) job.kind],
      [MediaJobKind.thumbnail, MediaJobKind.waveform],
    );
    h.expectEq(jobs.first.priority, MediaJobPriority.high);
    final thumb = jobs.first.spec as ThumbnailSpec;
    h.expectEq(thumb.time, const Duration(seconds: 1));
  });

  h.test('planner: 4K video also gets a proxy', () {
    final jobs = MediaJobPlanner.planForAsset(uhdAsset(), now: testNow);
    h.expectListEq(
      [for (final job in jobs) job.kind],
      [MediaJobKind.thumbnail, MediaJobKind.waveform, MediaJobKind.proxy],
    );
  });

  h.test(
    'planner: audio gets waveform + cover thumbnail; image thumb only',
    () {
      final audioJobs = MediaJobPlanner.planForAsset(
        audioAsset(),
        now: testNow,
      );
      h.expectListEq(
        [for (final job in audioJobs) job.kind],
        [MediaJobKind.thumbnail, MediaJobKind.waveform],
      );
      final noCover = MediaJobPlanner.planForAsset(
        audioAsset(),
        now: testNow,
        thumbnailCoverArt: false,
      );
      h.expectListEq(
        [for (final job in noCover) job.kind],
        [MediaJobKind.waveform],
      );

      final imageJobs = MediaJobPlanner.planForAsset(
        imageAsset(),
        now: testNow,
      );
      h.expectListEq(
        [for (final job in imageJobs) job.kind],
        [MediaJobKind.thumbnail],
      );
      h.expectEq((imageJobs.single.spec as ThumbnailSpec).time, Duration.zero);
    },
  );

  h.test('planner: silent video gets no waveform', () {
    final silent = ProbedMediaAsset(
      id: 'media-silent',
      uri: '/media/silent.mp4',
      probe: FfprobeParser.parse(legacyRotateTagJson),
    );
    final jobs = MediaJobPlanner.planForAsset(silent, now: testNow);
    h.expectListEq(
      [for (final job in jobs) job.kind],
      [MediaJobKind.thumbnail],
    );
  });

  h.test('planner de-duplicates against existing jobs, ids deterministic', () {
    final first = MediaJobPlanner.planForAsset(videoAsset(), now: testNow);
    final second = MediaJobPlanner.planForAsset(
      videoAsset(),
      now: testNow.add(const Duration(hours: 1)),
    );
    h.expectListEq(
      [for (final job in first) job.id],
      [for (final job in second) job.id],
    );
    final replanned = MediaJobPlanner.planForAsset(
      videoAsset(),
      now: testNow,
      existing: first,
    );
    h.expectEq(replanned.length, 0);
    // A failed job is not silently re-planned either.
    final failed = first.first.start(now: testNow).fail('boom', now: testNow);
    final afterFailure = MediaJobPlanner.planForAsset(
      videoAsset(),
      now: testNow,
      existing: [failed, first[1]],
    );
    h.expectEq(afterFailure.length, 0);
  });

  h.test('planner clamps thumbnail time inside short clips', () {
    final short = ProbedMediaAsset(
      id: 'media-short',
      uri: '/media/short.mp4',
      probe: MediaProbe(
        kind: MediaKind.video,
        duration: const Duration(milliseconds: 400),
        video: VideoStreamInfo(
          index: 0,
          codec: 'h264',
          width: 640,
          height: 360,
          fps: 30,
        ),
      ),
    );
    final jobs = MediaJobPlanner.planForAsset(
      short,
      now: testNow,
      thumbnailTime: const Duration(seconds: 5),
    );
    h.expectEq(
      (jobs.single.spec as ThumbnailSpec).time,
      const Duration(milliseconds: 300),
    );
  });

  h.test('filmstrip times are centred in equal slices', () {
    final times = MediaJobPlanner.filmstripTimes(
      const Duration(seconds: 10),
      5,
    );
    h.expectListEq(times, [
      const Duration(seconds: 1),
      const Duration(seconds: 3),
      const Duration(seconds: 5),
      const Duration(seconds: 7),
      const Duration(seconds: 9),
    ]);
    h.expectEq(MediaJobPlanner.filmstripTimes(Duration.zero, 5).length, 0);
    h.expectThrows<ArgumentError>(
      () => MediaJobPlanner.filmstripTimes(const Duration(seconds: 1), 0),
    );
  });
}
