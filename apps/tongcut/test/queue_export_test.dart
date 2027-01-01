import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_background.dart';
import 'package:tongcut/editor/export_dialog.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/export_queue_panel.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';

/// Export-completion slice: batch queue, background (non-blocking,
/// snapshot) export with pause/resume/cancel/retry + progress,
/// and cover/thumbnail PNG/JPEG export from the export graph.
/// Fake-gateway tests drive the queue deterministically; real-
/// FFmpeg tests prove batch + cover files and a real SIGSTOP
/// pause. Real-device background behaviour remains NOT RUN.
class _Run {
  _Run(this.args, this.onProgress);
  final List<String> args;
  final void Function(double)? onProgress;
  final completer = Completer<int>();
  var paused = false;
  var cancelled = false;

  void succeed() {
    File(args.last).writeAsBytesSync(List.filled(2048, 9));
    onProgress?.call(1.0);
    if (!completer.isCompleted) completer.complete(0);
  }

  void fail() {
    File(args.last).writeAsBytesSync(List.filled(64, 1));
    if (!completer.isCompleted) {
      completer.completeError(
        MediaGatewayException('FFmpeg export failed (exit 1).'),
      );
    }
  }
}

class _FakeGateway extends MediaGateway {
  _FakeGateway({this.pauseSupported = true, this.encoders});

  final bool pauseSupported;
  final Set<EncoderKind>? encoders;
  final runs = <_Run>[];

  @override
  bool get exportPauseSupported => pauseSupported;

  static final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGN48aj8PwAIOANBjJBr7AAAAABJRU5ErkJggg==',
  );

  @override
  Future<String> probeJson(String path) async => jsonEncode({
    'streams': [
      {
        'index': 0,
        'codec_name': 'h264',
        'codec_type': 'video',
        'width': 320,
        'height': 240,
        'pix_fmt': 'yuv420p',
        'r_frame_rate': '30/1',
        'avg_frame_rate': '30/1',
        'duration': '2.000000',
        'disposition': {'attached_pic': 0},
      },
      {
        'index': 1,
        'codec_name': 'aac',
        'codec_type': 'audio',
        'sample_rate': '48000',
        'channels': 2,
        'duration': '2.000000',
        'disposition': {'attached_pic': 0},
      },
    ],
    'format': {'format_name': 'mov,mp4', 'duration': '2.000000', 'size': '1'},
  });

  @override
  Future<Uint8List?> extractFrame(
    String path, {
    required Duration at,
    int maxWidth = 480,
  }) async => Uint8List.fromList(_png);

  @override
  Future<String> generateSampleClip(
    String outputPath, {
    Duration duration = const Duration(seconds: 6),
    int width = 320,
    int height = 240,
    int fps = 30,
  }) async {
    File(outputPath).writeAsBytesSync([0, 1, 2, 3]);
    return outputPath;
  }

  @override
  Future<EncoderProbeResult> probeEncoders() async => EncoderProbeResult(
    encoders: encoders ?? EncoderKind.values.toSet(),
    hardwareAccelerated: false,
    source: 'fake probe',
  );

  @override
  Future<String> pickH264Encoder() async => 'libopenh264';

  @override
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  }) {
    final run = _Run(args, onProgress);
    runs.add(run);
    return ExportRun(
      run.completer.future,
      () {
        run.cancelled = true;
        if (!run.completer.isCompleted) run.completer.complete(-1);
      },
      pauseSupported: pauseSupported,
      pause: () {
        run.paused = true;
        return pauseSupported;
      },
      resume: () {
        run.paused = false;
        return pauseSupported;
      },
    );
  }
}

class _FakeKeeper implements ExportBackgroundKeeper {
  var starts = 0;
  var stops = 0;
  var updates = 0;

  @override
  String get label => 'fake background keeper';

  @override
  Future<void> start(String title) async => starts++;

  @override
  Future<void> update(double progress, String detail) async => updates++;

  @override
  Future<void> stop() async => stops++;
}

bool _hasFfmpeg() {
  final ffmpeg = Platform.environment['TONGCUT_FFMPEG'] ?? 'ffmpeg';
  final ffprobe = Platform.environment['TONGCUT_FFPROBE'] ?? 'ffprobe';
  try {
    return Process.runSync(ffmpeg, ['-version']).exitCode == 0 &&
        Process.runSync(ffprobe, ['-version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

Future<void> _until(bool Function() condition, {String reason = ''}) async {
  for (var i = 0; i < 6000; i++) {
    // up to 60s for real encodes
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('condition not met: $reason');
}

void main() {
  late Directory tempDir;
  late _FakeGateway gateway;
  late _FakeKeeper keeper;
  late EditorController controller;

  Future<void> setUpController({_FakeGateway? fake}) async {
    gateway = fake ?? _FakeGateway();
    keeper = _FakeKeeper();
    controller = EditorController(
      gateway: gateway,
      exportBackgroundKeeper: keeper,
    );
    controller.setCanvas(core.CanvasSettings.horizontal16x9());
    await controller.importFile('/media/a.mp4');
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tongcut-exportq-test');
    await setUpController();
  });

  tearDown(() async {
    controller.dispose();
    await tempDir.delete(recursive: true);
  });

  ExportQueueRequest request(String name, {ResolutionTier? tier}) =>
      ExportQueueRequest(
        preset: controller.presetForExport(tier: tier ?? ResolutionTier.p720),
        finalOutputPath: '${tempDir.path}/$name.mp4',
      );

  test('batch runs sequentially in background from a snapshot', () async {
    final result = await controller.enqueueExports([
      request('a-720'),
      request('a-1080', tier: ResolutionTier.p1080),
      request('a-gif'),
    ]);
    // Third request reuses mp4 preset name only; fix path ext is mp4.
    expect(result.jobs, hasLength(3));
    expect(result.refusals, isEmpty);
    expect(keeper.starts, 1);
    // Enqueue returned immediately; only the first job is encoding.
    await _until(() => gateway.runs.length == 1, reason: 'first started');
    expect(result.jobs[0].state, ExportJobState.running);
    expect(result.jobs[1].state, ExportJobState.queued);
    expect(result.jobs[2].state, ExportJobState.queued);
    // Editing continues and does not change queued jobs: delete
    // the only clip — the snapshot still exports.
    final clip = controller.videoTrack!.clips.single;
    controller.applyTimeline(controller.timeline.removeClip(clip.id));
    expect(controller.timeline.duration, Duration.zero);

    gateway.runs[0].onProgress?.call(0.5);
    expect(result.jobs[0].progress, 0.5);
    expect(controller.exportOverallProgress, closeTo(0.5 / 3, 1e-9));
    gateway.runs[0].succeed();
    await _until(() => gateway.runs.length == 2, reason: 'second started');
    expect(result.jobs[0].state, ExportJobState.completed);
    expect(File('${tempDir.path}/a-720.mp4').existsSync(), isTrue);
    expect(File('${tempDir.path}/a-720.mp4.part').existsSync(), isFalse);

    gateway.runs[1].succeed();
    await _until(() => gateway.runs.length == 3, reason: 'third started');
    gateway.runs[2].succeed();
    await _until(
      () => result.jobs.every((j) => j.state == ExportJobState.completed),
      reason: 'batch complete',
    );
    expect(controller.exportOverallProgress, 1);
    expect(controller.lastExportedFilePath, '${tempDir.path}/a-gif.mp4');
    await _until(() => keeper.stops == 1, reason: 'keeper stopped');
  });

  test('batch refusals are reported per item, rest still queue', () async {
    controller.dispose();
    await setUpController(
      fake: _FakeGateway(
        encoders: EncoderKind.values.toSet()..remove(EncoderKind.av1),
      ),
    );
    final av1 = controller.presetForExport(videoCodec: VideoCodec.av1);
    final result = await controller.enqueueExports([
      request('ok'),
      ExportQueueRequest(
        preset: av1,
        finalOutputPath: '${tempDir.path}/av1.mp4',
      ),
      request('ok'), // duplicate output path
    ]);
    expect(result.jobs, hasLength(1));
    expect(result.refusals, hasLength(2));
    expect(result.refusals.join(' '), contains('av1'));
    expect(result.refusals.join(' '), contains('already targets'));
    await _until(() => gateway.runs.length == 1);
    gateway.runs.single.succeed();
    await _until(() => result.jobs.single.state == ExportJobState.completed);
  });

  test('pause holds queued job; resume releases; cancel held job', () async {
    final result = await controller.enqueueExports([
      request('one'),
      request('two'),
      request('three'),
    ]);
    await _until(() => gateway.runs.length == 1);
    final held = result.jobs[1];
    final dropped = result.jobs[2];
    expect(await controller.pauseExportJob(held.id), isTrue);
    expect(held.state, ExportJobState.paused);
    expect(controller.cancelExportJob(dropped.id), isTrue);
    expect(dropped.state, ExportJobState.cancelled);
    expect(dropped.galleryVisible, isFalse);

    gateway.runs[0].succeed();
    // Held job must not start on its own.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(gateway.runs, hasLength(1));
    expect(held.state, ExportJobState.paused);

    expect(await controller.resumeExportJob(held.id), isTrue);
    await _until(() => gateway.runs.length == 2, reason: 'held released');
    gateway.runs[1].succeed();
    await _until(() => held.state == ExportJobState.completed);
    expect(File('${tempDir.path}/three.mp4').existsSync(), isFalse);
  });

  test('pause/resume running job suspends the encoder run', () async {
    final result = await controller.enqueueExports([request('run')]);
    await _until(() => gateway.runs.length == 1);
    final job = result.jobs.single;
    gateway.runs.single.onProgress?.call(0.4);
    expect(await controller.pauseExportJob(job.id), isTrue);
    expect(job.state, ExportJobState.paused);
    expect(gateway.runs.single.paused, isTrue);
    expect(job.progress, 0.4);
    expect(await controller.resumeExportJob(job.id), isTrue);
    expect(job.state, ExportJobState.running);
    expect(gateway.runs.single.paused, isFalse);
    gateway.runs.single.succeed();
    await _until(() => job.state == ExportJobState.completed);
  });

  test('pause running refused honestly when platform cannot suspend', () async {
    controller.dispose();
    await setUpController(fake: _FakeGateway(pauseSupported: false));
    final result = await controller.enqueueExports([request('ios')]);
    await _until(() => gateway.runs.length == 1);
    final job = result.jobs.single;
    expect(controller.runningExportPauseSupported, isFalse);
    expect(await controller.pauseExportJob(job.id), isFalse);
    expect(job.state, ExportJobState.running);
    expect(controller.status, contains('not supported'));
    // Cancel still works and deletes the partial.
    expect(controller.cancelExportJob(job.id), isTrue);
    await _until(() => job.state == ExportJobState.cancelled);
    expect(File('${tempDir.path}/ios.mp4').existsSync(), isFalse);
    expect(File('${tempDir.path}/ios.mp4.part').existsSync(), isFalse);
  });

  test(
    'cancel running deletes partial and next job runs; retry failed',
    () async {
      final result = await controller.enqueueExports([
        request('first'),
        request('second'),
      ]);
      await _until(() => gateway.runs.length == 1);
      // Partial exists while encoding.
      File(gateway.runs[0].args.last).writeAsBytesSync([1, 2, 3]);
      expect(controller.cancelExportJob(result.jobs[0].id), isTrue);
      await _until(() => gateway.runs.length == 2, reason: 'next after cancel');
      expect(result.jobs[0].state, ExportJobState.cancelled);
      expect(File('${tempDir.path}/first.mp4').existsSync(), isFalse);
      expect(File('${tempDir.path}/first.mp4.part').existsSync(), isFalse);

      gateway.runs[1].fail();
      await _until(() => result.jobs[1].state == ExportJobState.failed);
      expect(File('${tempDir.path}/second.mp4').existsSync(), isFalse);
      expect(File('${tempDir.path}/second.mp4.part').existsSync(), isFalse);
      expect(result.jobs[1].canRetry, isTrue);

      expect(controller.retryExportJob(result.jobs[1].id), isTrue);
      await _until(() => gateway.runs.length == 3, reason: 'retry runs');
      gateway.runs[2].succeed();
      await _until(() => result.jobs[1].state == ExportJobState.completed);
      expect(File('${tempDir.path}/second.mp4').existsSync(), isTrue);
      expect(controller.clearFinishedExports(), 2);
      expect(controller.exportQueue.jobs, isEmpty);
    },
  );

  test('cover planner: exact graph, seek, image tail; range refused', () async {
    final preset = coverPresetForCanvas(
      controller.project.canvas,
      tier: ResolutionTier.p720,
      container: ExportContainer.jpg,
    );
    final plan = planCoverExport(
      project: controller.project,
      bin: controller.binById,
      preset: preset,
      tempOutputPath: '${tempDir.path}/cover.jpg.part',
      at: const Duration(milliseconds: 1200),
    );
    final joined = plan.args.join(' ');
    expect(joined, contains('-map [vfinal]'));
    expect(joined, contains('-ss 1.200'));
    expect(joined, contains('-frames:v 1'));
    expect(joined, contains('-c:v mjpeg'));
    expect(joined, contains('-f image2'));
    expect(joined, contains('[afinal]anullsink'));
    expect(plan.args, isNot(contains('[afinal]')));
    expect(
      () => planCoverExport(
        project: controller.project,
        bin: controller.binById,
        preset: preset,
        tempOutputPath: '${tempDir.path}/cover.jpg.part',
        at: const Duration(seconds: 5), // timeline is 2s
      ),
      throwsStateError,
    );
    expect(
      () => coverPresetForCanvas(
        controller.project.canvas,
        container: ExportContainer.mp4,
      ),
      throwsArgumentError,
    );
  });

  test(
    'cover job queues, completes and is labelled with its instant',
    () async {
      final preset = coverPresetForCanvas(
        controller.project.canvas,
        tier: ResolutionTier.p720,
      );
      final result = await controller.enqueueExports([
        ExportQueueRequest(
          preset: preset,
          finalOutputPath: '${tempDir.path}/cover.png',
          coverAt: const Duration(seconds: 1),
        ),
      ]);
      expect(result.jobs, hasLength(1));
      expect(
        controller.coverAtForJob(result.jobs.single.id),
        const Duration(seconds: 1),
      );
      await _until(() => gateway.runs.length == 1);
      expect(gateway.runs.single.args.join(' '), contains('-c:v png'));
      gateway.runs.single.succeed();
      await _until(() => result.jobs.single.state == ExportJobState.completed);
      expect(File('${tempDir.path}/cover.png').existsSync(), isTrue);
      expect(controller.status, contains('Cover exported'));
    },
  );

  testWidgets('dialog batch + cover selections return choices', (tester) async {
    ExportSelection? selection;
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () async {
                selection = await showDialog<ExportSelection>(
                  context: context,
                  builder: (_) => ExportDialog(
                    presetFor: (sel) => controller.presetForExport(
                      tier: sel.tier,
                      fps: sel.fps,
                      videoCodec: sel.format.codec,
                      container: sel.format.container,
                    ),
                    checkCapability: controller.checkCapability,
                    duration: const Duration(seconds: 12),
                    initialCoverAt: const Duration(seconds: 3),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // Batch section: 1080p+720p pre-ticked, tick GIF too.
    final gifTile = find.byKey(const Key('export-batch--gif'));
    await tester.ensureVisible(gifTile);
    await tester.tap(gifTile);
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('export-batch-confirm')));
    await tester.tap(find.byKey(const Key('export-batch-confirm')));
    await tester.pumpAndSettle();
    expect(selection?.action, ExportAction.batch);
    expect(
      selection?.batch.map((b) => b.suffix),
      containsAll(['-1080p', '-720p', '-gif']),
    );

    // Reopen for cover.
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final jpgChip = find.byKey(const Key('export-cover-jpg'));
    await tester.ensureVisible(jpgChip);
    await tester.tap(jpgChip);
    await tester.pump();
    expect(
      tester
          .widget<Text>(find.byKey(const Key('export-cover-time-label')))
          .data,
      contains('3.0s'),
    );
    await tester.ensureVisible(find.byKey(const Key('export-cover-confirm')));
    await tester.tap(find.byKey(const Key('export-cover-confirm')));
    await tester.pumpAndSettle();
    expect(selection?.action, ExportAction.cover);
    expect(selection?.cover?.container, ExportContainer.jpg);
    expect(selection?.cover?.at, const Duration(seconds: 3));
  });

  testWidgets('queue panel lists jobs with working controls', (tester) async {
    // Widget tests run in fake async: drive the queue with
    // pumps, not real delays.
    Future<void> pumpUntil(bool Function() condition) async {
      for (var i = 0; i < 100 && !condition(); i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(condition(), isTrue);
    }

    final result = await controller.enqueueExports([
      request('panel-a'),
      request('panel-b'),
    ]);
    await pumpUntil(() => gateway.runs.length == 1);
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: Scaffold(body: ExportQueuePanel(controller: controller)),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('export-queue-overall')), findsOneWidget);
    expect(
      find.byKey(const Key('export-queue-background-note')),
      findsOneWidget,
    );
    expect(find.textContaining('fake background keeper'), findsOneWidget);
    // Hold the queued job from the panel, then resume it.
    final heldId = result.jobs[1].id;
    await tester.tap(find.byKey(Key('export-job-pause-$heldId')));
    await tester.pump();
    expect(result.jobs[1].state, ExportJobState.paused);
    expect(find.textContaining('Held'), findsOneWidget);
    await tester.tap(find.byKey(Key('export-job-resume-$heldId')));
    await tester.pump();
    expect(result.jobs[1].state, ExportJobState.queued);
    // Cancel the running job from the panel.
    await tester.tap(find.byKey(Key('export-job-cancel-${result.jobs[0].id}')));
    await tester.pump();
    expect(result.jobs[0].state, ExportJobState.cancelled);
    await pumpUntil(() => gateway.runs.length == 2);
    gateway.runs[1].succeed();
    await pumpUntil(() => result.jobs[1].state == ExportJobState.completed);
  });

  test(
    'real FFmpeg batch + cover PNG/JPEG files verified',
    () async {
      final realGateway = ProcessMediaGateway();
      final real = EditorController(
        gateway: realGateway,
        exportBackgroundKeeper: _FakeKeeper(),
      );
      addTearDown(real.dispose);
      real.setCanvas(core.CanvasSettings.horizontal16x9());
      final clip = '${tempDir.path}/src.mp4';
      await realGateway.generateSampleClip(
        clip,
        duration: const Duration(seconds: 3),
      );
      expect(await real.importFile(clip), isTrue, reason: real.status);
      final result = await real.enqueueExports([
        ExportQueueRequest(
          preset: real.presetForExport(tier: ResolutionTier.p720),
          finalOutputPath: '${tempDir.path}/batch-720p.mp4',
        ),
        ExportQueueRequest(
          preset: real.presetForExport(
            videoCodec: VideoCodec.none,
            container: ExportContainer.mp3,
          ),
          finalOutputPath: '${tempDir.path}/batch-audio.mp3',
        ),
        ExportQueueRequest(
          preset: coverPresetForCanvas(
            real.project.canvas,
            tier: ResolutionTier.p720,
          ),
          finalOutputPath: '${tempDir.path}/cover.png',
          coverAt: const Duration(seconds: 1),
        ),
        ExportQueueRequest(
          preset: coverPresetForCanvas(
            real.project.canvas,
            tier: ResolutionTier.p720,
            container: ExportContainer.jpg,
          ),
          finalOutputPath: '${tempDir.path}/cover.jpg',
          coverAt: const Duration(milliseconds: 1500),
        ),
      ]);
      expect(result.refusals, isEmpty, reason: '${result.refusals}');
      expect(result.jobs, hasLength(4));
      await _until(
        () => result.jobs.every((j) => j.state == ExportJobState.completed),
        reason:
            'real batch complete: '
            '${result.jobs.map((j) => '${j.state} ${j.failureReason}')} '
            '${real.status}',
      );
      for (final name in [
        'batch-720p.mp4',
        'batch-audio.mp3',
        'cover.png',
        'cover.jpg',
      ]) {
        final file = File('${tempDir.path}/$name');
        expect(file.existsSync(), isTrue, reason: name);
        expect(file.lengthSync(), greaterThan(1000), reason: name);
        expect(
          File('${tempDir.path}/$name.part').existsSync(),
          isFalse,
          reason: '$name partial promoted, not left behind',
        );
      }
      // Cover dimensions/codec via ffprobe: 1280x720 stills.
      final ffprobe = Platform.environment['TONGCUT_FFPROBE'] ?? 'ffprobe';
      for (final (name, codec) in [
        ('cover.png', 'png'),
        ('cover.jpg', 'mjpeg'),
        ('batch-720p.mp4', 'h264'),
      ]) {
        final probe = await Process.run(ffprobe, [
          '-v',
          'error',
          '-select_streams',
          'v:0',
          '-show_entries',
          'stream=codec_name,width,height',
          '-of',
          'json',
          '${tempDir.path}/$name',
        ]);
        expect(probe.exitCode, 0, reason: '$name ${probe.stderr}');
        final stream =
            (jsonDecode(probe.stdout as String)['streams'] as List).single
                as Map;
        expect(stream['codec_name'], codec, reason: name);
        expect(stream['width'], 1280, reason: name);
        expect(stream['height'], 720, reason: name);
      }
    },
    skip: _hasFfmpeg() ? false : 'ffmpeg/ffprobe not available',
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'real FFmpeg pause (SIGSTOP) stalls progress, resume continues',
    () async {
      final gateway = ProcessMediaGateway();
      var lastProgress = 0.0;
      var progressEvents = 0;
      final run = gateway.runExport(
        [
          '-y',
          '-re',
          '-f',
          'lavfi',
          '-i',
          'testsrc2=size=320x240:rate=30:duration=20',
          '-c:v',
          await gateway.pickH264Encoder(),
          '-pix_fmt',
          'yuv420p',
          '-f',
          'mp4',
          '${tempDir.path}/pause-proof.mp4.part',
        ],
        totalDuration: const Duration(seconds: 20),
        onProgress: (p) {
          lastProgress = p;
          progressEvents++;
        },
      );
      expect(run.pauseSupported, isTrue);
      await _until(() => progressEvents > 2, reason: 'encode progressing');
      expect(run.pause(), isTrue);
      // Let any in-flight progress flush, then progress must stall.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final stalledAt = lastProgress;
      final eventsAtStall = progressEvents;
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(
        progressEvents,
        eventsAtStall,
        reason: 'no progress while SIGSTOP-paused',
      );
      expect(lastProgress, stalledAt);
      expect(run.resume(), isTrue);
      await _until(
        () => progressEvents > eventsAtStall,
        reason: 'progress resumes after SIGCONT',
      );
      run.cancel();
      expect(await run.done, isNot(0));
    },
    skip: _hasFfmpeg() && !Platform.isWindows
        ? false
        : 'ffmpeg not available or no SIGSTOP on this platform',
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
