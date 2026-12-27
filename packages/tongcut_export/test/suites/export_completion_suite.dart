import 'package:tongcut_export/tongcut_export.dart';

import '../harness.dart';

/// Export-completion slice: cover/thumbnail still presets
/// (PNG/JPEG), their capability + FFmpeg args, and holding a
/// queued batch job before it starts.
void runExportCompletionSuite(Harness h) {
  ExportPreset cover(ExportContainer c) => ExportPreset(
        id: 'cover-${c.extension}',
        label: 'Cover ${c.extension.toUpperCase()}',
        tier: ResolutionTier.p720,
        container: c,
        widthOverride: 720,
        heightOverride: 1280,
      );

  h.test('cover presets: image containers, no audio, nominal h264 only', () {
    final png = cover(ExportContainer.png);
    h.expectTrue(png.isImage);
    h.expectFalse(png.hasAudio);
    h.expectFalse(png.isAudioOnly);
    h.expectEq(png.width, 720);
    h.expectEq(png.height, 1280);
    h.expectTrue(cover(ExportContainer.jpg).isImage);
    h.expectThrows<ArgumentError>(
      () => ExportPreset(
        id: 'bad',
        label: 'bad',
        container: ExportContainer.png,
        videoCodec: VideoCodec.h265,
      ),
    );
    // Estimate is one frame, not duration-scaled.
    h.expectEq(
      png.estimateBytes(const Duration(seconds: 5)),
      png.estimateBytes(const Duration(minutes: 5)),
    );
    h.expectTrue(
      png.estimateBytes(Duration.zero) >
          cover(ExportContainer.jpg).estimateBytes(Duration.zero),
    );
  });

  h.test('cover capability: png/mjpeg encoder required, unknown warns', () {
    const checker = CapabilityChecker();
    final all = EncoderProbeResult(encoders: EncoderKind.values.toSet());
    h.expectTrue(checker.check(cover(ExportContainer.png), all).canExport);
    h.expectTrue(checker.check(cover(ExportContainer.jpg), all).canExport);
    final noPng = EncoderProbeResult(
      encoders: EncoderKind.values.toSet()..remove(EncoderKind.png),
    );
    final refused = checker.check(cover(ExportContainer.png), noPng);
    h.expectEq(refused.verdict, CapabilityVerdict.refuse);
    h.expectTrue(
      refused.issues.any((i) => i.code == 'missing_encoder'),
    );
    // A cover needs no AAC/video encoder: png alone is enough.
    final pngOnly = checker.check(
      cover(ExportContainer.png),
      const EncoderProbeResult(encoders: {EncoderKind.png}),
    );
    h.expectTrue(pngOnly.canExport);
    final unknown = checker.check(
      cover(ExportContainer.jpg),
      const EncoderProbeResult.unknown(),
    );
    h.expectEq(unknown.verdict, CapabilityVerdict.warn);
  });

  h.test('cover ffmpeg args: one frame, image2, png/mjpeg encoder', () {
    const builder = FfmpegArgsBuilder();
    final pngArgs = builder.encodingArgs(
      preset: cover(ExportContainer.png),
      outputPath: '/tmp/cover.png.part',
      fitToFrame: false,
    );
    h.expectEq(pngArgs.join(' '),
        '-frames:v 1 -an -c:v png -f image2 /tmp/cover.png.part');
    final jpgArgs = builder.encodingArgs(
      preset: cover(ExportContainer.jpg),
      outputPath: '/tmp/cover.jpg.part',
      fitToFrame: false,
    );
    h.expectTrue(jpgArgs.contains('mjpeg'));
    h.expectTrue(jpgArgs.contains('-q:v'));
    h.expectFalse(jpgArgs.contains('aac'));
  });

  h.test('batch queue: pause holds a queued job, resume releases it', () {
    final q = ExportQueue();
    ExportJob job(String id) => ExportJob(
          id: id,
          preset: ExportPreset(id: 'p$id', label: 'p$id'),
          inputPath: 'in.mp4',
          finalOutputPath: '/out/$id.mp4',
        );
    q.enqueue(job('a'));
    q.enqueue(job('b'));
    q.pause('b'); // held before starting
    h.expectEq(q.jobById('b').state, ExportJobState.paused);
    h.expectEq(q.jobById('b').attempts, 0);
    final started = q.startNext();
    h.expectEq(started.single.id, 'a');
    q.updateProgress('a', 1);
    q.complete('a');
    // Held job still does not start on its own.
    h.expectEq(q.startNext().length, 0);
    q.resume('b');
    h.expectEq(q.jobById('b').state, ExportJobState.queued);
    h.expectEq(q.startNext().single.id, 'b');
    h.expectEq(q.jobById('b').attempts, 1);
    q.updateProgress('b', 1);
    q.complete('b');
    h.expectEq(q.overallProgress, 1);
  });

  h.test('batch queue: cancel a held job deletes partial, never gallery', () {
    final q = ExportQueue();
    q.enqueue(
      ExportJob(
        id: 'c',
        preset: cover(ExportContainer.png),
        inputPath: 'in.mp4',
        finalOutputPath: '/out/cover.png',
      ),
    );
    q.pause('c');
    q.cancel('c');
    h.expectEq(q.jobById('c').state, ExportJobState.cancelled);
    h.expectFalse(q.jobById('c').galleryVisible);
    h.expectEq(
      q.jobById('c').pendingFileAction,
      PendingFileAction.deletePartial,
    );
  });
}
