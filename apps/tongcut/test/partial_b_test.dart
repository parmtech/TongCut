import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_background.dart';
import 'package:tongcut/editor/export_queue_store.dart';
import 'package:tongcut/editor/media_depth.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/native_media_bridge.dart';
import 'package:tongcut/photo/photo_effects.dart';
import 'package:tongcut/photo/photo_exporter.dart';
import 'package:tongcut/share/share_sheet.dart';
import 'package:tongcut_beauty/tongcut_beauty.dart' as beauty;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';

/// Slice B: persisted export queue + pause/resume on every
/// platform (incl. iOS checkpoint / Windows thread-suspend
/// contract), mobile media link choice + recursive relink,
/// photo effects in photo mode, Linux portal/file-manager
/// share. Host tests only — real-device behaviour NOT RUN.
class _Run {
  _Run(this.args, this.onProgress);
  final List<String> args;
  final void Function(double)? onProgress;
  final completer = Completer<int>();
  var cancelled = false;
  void succeed() {
    File(args.last).writeAsBytesSync(List.filled(1024, 7));
    onProgress?.call(1);
    if (!completer.isCompleted) completer.complete(0);
  }
}

class _FakeGateway extends MediaGateway {
  _FakeGateway({this.mode = ExportPauseMode.suspendProcess});
  final ExportPauseMode mode;
  final runs = <_Run>[];
  var asyncPauses = 0;
  var asyncResumes = 0;

  @override
  bool get exportPauseSupported => mode != ExportPauseMode.unsupported;
  @override
  ExportPauseMode get exportPauseMode => mode;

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
  }) async => null;

  @override
  Future<String> generateSampleClip(
    String outputPath, {
    Duration duration = const Duration(seconds: 6),
    int width = 320,
    int height = 240,
    int fps = 30,
  }) async => outputPath;

  @override
  Future<EncoderProbeResult> probeEncoders() async => EncoderProbeResult(
    encoders: EncoderKind.values.toSet(),
    hardwareAccelerated: false,
    source: 'fake',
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
        File(args.last).writeAsBytesSync(List.filled(32, 1));
        if (!run.completer.isCompleted) run.completer.complete(-1);
      },
      pauseSupported:
          mode == ExportPauseMode.suspendProcess ||
          mode == ExportPauseMode.suspendThreads,
      pause: () => mode == ExportPauseMode.suspendProcess,
      resume: () => mode == ExportPauseMode.suspendProcess,
      pauseAsync: mode == ExportPauseMode.suspendThreads
          ? () async {
              asyncPauses++;
              return true;
            }
          : null,
      resumeAsync: mode == ExportPauseMode.suspendThreads
          ? () async {
              asyncResumes++;
              return true;
            }
          : null,
    );
  }
}

class _FakeKeeper implements ExportBackgroundKeeper {
  @override
  String get label => 'fake';
  @override
  Future<void> start(String title) async {}
  @override
  Future<void> update(double progress, String detail) async {}
  @override
  Future<void> stop() async {}
}

class _FakeBridge extends NativeMediaBridge {
  _FakeBridge(this.picked, {this.resolvedPath});
  final List<PickedMedia> picked;
  final String? resolvedPath;
  core.MediaReferenceMode? lastMode;

  @override
  Future<List<PickedMedia>> pickMediaDetailed({
    required bool gallery,
    required core.MediaReferenceMode mode,
  }) async {
    lastMode = mode;
    return picked;
  }

  @override
  Future<String?> resolveLinkedMedia({
    String? linkUri,
    String? linkBookmark,
  }) async => resolvedPath;

  @override
  Future<List<String>> pickMedia({required bool gallery}) async => [
    for (final p in picked) p.path,
  ];
  @override
  Future<String> publishExport(String path, String displayName) async =>
      'gallery://x';
  @override
  Future<String> publishPhoto(String path, String displayName) async =>
      'gallery://p';
  @override
  Future<String> importsDir() async => Directory.systemTemp.path;
  @override
  Future<String> exportsDir() async => Directory.systemTemp.path;
  @override
  Future<String> appFilesDir() async => Directory.systemTemp.path;
  @override
  Future<String> appSupportDir() async => Directory.systemTemp.path;
  @override
  Future<String> draftsDir() async => Directory.systemTemp.path;
}

Future<void> _until(bool Function() condition, {String reason = ''}) async {
  for (var i = 0; i < 2000; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('condition not met: $reason');
}

void main() {
  late Directory tempDir;
  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tongcut-partialb');
  });
  tearDown(() async => tempDir.delete(recursive: true));

  Future<EditorController> makeController(
    _FakeGateway gateway, {
    ExportQueueStore? store,
    NativeMediaBridge? bridge,
  }) async {
    final controller = EditorController(
      gateway: gateway,
      nativeBridge: bridge,
      exportBackgroundKeeper: _FakeKeeper(),
      exportQueueStore: store,
    );
    controller.setCanvas(core.CanvasSettings.horizontal16x9());
    await controller.importFile('/media/a.mp4');
    return controller;
  }

  ExportQueueRequest request(EditorController c, String name) =>
      ExportQueueRequest(
        preset: c.presetForExport(tier: ResolutionTier.p720),
        finalOutputPath: '${tempDir.path}/$name.mp4',
      );

  group('persisted export queue (1.11/6.11)', () {
    test('preset + job JSON round-trip exactly', () {
      final preset = ExportPreset(
        id: 'x',
        label: 'X',
        tier: ResolutionTier.p1080,
        size: PlatformSize.vertical916,
        fps: 50,
        videoCodec: VideoCodec.h265,
        container: ExportContainer.mov,
        videoBitrateKbps: 12345,
        widthOverride: 720,
        heightOverride: 1280,
      );
      final restored = ExportPreset.fromJson(
        jsonDecode(jsonEncode(preset.toJson())) as Map<String, Object?>,
      );
      expect(restored.videoBitrateKbps, 12345);
      expect(restored.widthOverride, 720);
      expect(restored.container, ExportContainer.mov);
      expect(
        () => ExportPreset.fromJson({...preset.toJson(), 'fps': 999}),
        throwsArgumentError,
      );
      final job = ExportJob.restored(
        id: 'export-9',
        preset: preset,
        inputPath: 'media-1',
        finalOutputPath: '/tmp/x.mov',
        state: ExportJobState.paused,
        attempts: 1,
        progress: 0.4,
      );
      final queue = ExportQueue()..enqueue(job);
      queue.requeuePaused(job.id);
      expect(job.state, ExportJobState.queued);
      expect(job.progress, 0);
      expect(
        () => ExportJob.restored(
          id: 'y',
          preset: preset,
          inputPath: '',
          finalOutputPath: '/tmp/y.mov',
          state: ExportJobState.running,
          attempts: 1,
          progress: 0,
        ),
        throwsArgumentError,
      );
    });

    test(
      'store: running restores held/interrupted, corrupt quarantined',
      () async {
        final file = File('${tempDir.path}/queue.json');
        final store = ExportQueueStore(file);
        final gateway = _FakeGateway();
        final controller = await makeController(gateway, store: store);
        final result = await controller.enqueueExports([
          request(controller, 'one'),
          request(controller, 'two'),
        ]);
        await _until(() => gateway.runs.length == 1);
        // Hold the queued second job; first is running.
        expect(await controller.pauseExportJob(result.jobs[1].id), isTrue);
        expect(file.existsSync(), isTrue);
        // Simulate app death: dispose checkpoint-holds running.
        controller.dispose();

        final gateway2 = _FakeGateway();
        final restored = await makeController(gateway2, store: store);
        expect(restored.exportQueue.jobs, hasLength(2));
        final held = restored.exportQueue.jobs
            .where((j) => j.state == ExportJobState.paused)
            .toList();
        expect(held, hasLength(2));
        expect(
          held.where((j) => restored.exportJobRestartsOnResume(j.id)),
          hasLength(1),
          reason: 'interrupted running job restarts on resume',
        );
        // Resume the interrupted job: re-encodes and completes.
        final interrupted = held.firstWhere(
          (j) => restored.exportJobRestartsOnResume(j.id),
        );
        expect(await restored.resumeExportJob(interrupted.id), isTrue);
        await _until(() => gateway2.runs.isNotEmpty);
        gateway2.runs.first.succeed();
        await _until(() => interrupted.state == ExportJobState.completed);
        expect(File(interrupted.finalOutputPath).existsSync(), isTrue);
        restored.dispose();

        file.writeAsStringSync('{not json');
        final load = store.load();
        expect(load.entries, isEmpty);
        expect(load.error, contains('corrupt'));
        expect(
          tempDir.listSync().any((e) => e.path.contains('.corrupt-')),
          isTrue,
        );
      },
    );

    test('queued jobs auto-resume after restart', () async {
      final file = File('${tempDir.path}/queue2.json');
      final store = ExportQueueStore(file);
      final gateway = _FakeGateway();
      final controller = await makeController(gateway, store: store);
      final result = await controller.enqueueExports([
        request(controller, 'a'),
        request(controller, 'b'),
      ]);
      await _until(() => gateway.runs.length == 1);
      gateway.runs.first.succeed();
      await _until(() => gateway.runs.length == 2);
      // Second job running at "death"; add a third queued.
      final third = await controller.enqueueExports([request(controller, 'c')]);
      expect(third.jobs.single.state, ExportJobState.queued);
      controller.dispose();

      final gateway2 = _FakeGateway();
      final restored = EditorController(
        gateway: gateway2,
        exportBackgroundKeeper: _FakeKeeper(),
        exportQueueStore: store,
      );
      // Queued job auto-started without any user action.
      await _until(() => gateway2.runs.isNotEmpty, reason: 'auto-resume');
      gateway2.runs.first.succeed();
      await _until(
        () => restored.exportQueue.jobs.any(
          (j) => j.state == ExportJobState.completed,
        ),
      );
      expect(result.jobs, hasLength(2));
      restored.dispose();
    });
  });

  group('running pause every platform', () {
    test('iOS checkpoint: pause holds, resume re-encodes', () async {
      final gateway = _FakeGateway(mode: ExportPauseMode.checkpointRestart);
      final controller = await makeController(gateway);
      expect(controller.runningExportPauseSupported, isTrue);
      expect(controller.exportPauseModeLabel, contains('re-encodes'));
      final result = await controller.enqueueExports([
        request(controller, 'ios'),
      ]);
      await _until(() => gateway.runs.length == 1);
      gateway.runs.first.onProgress?.call(0.5);
      expect(await controller.pauseExportJob(result.jobs.single.id), isTrue);
      await _until(() => gateway.runs.first.cancelled);
      expect(result.jobs.single.state, ExportJobState.paused);
      expect(
        controller.exportJobRestartsOnResume(result.jobs.single.id),
        isTrue,
      );
      expect(
        File(result.jobs.single.tempOutputPath).existsSync(),
        isFalse,
        reason: 'checkpoint partial deleted',
      );
      expect(await controller.resumeExportJob(result.jobs.single.id), isTrue);
      await _until(() => gateway.runs.length == 2, reason: 're-encode');
      expect(result.jobs.single.attempts, 2);
      gateway.runs[1].succeed();
      await _until(() => result.jobs.single.state == ExportJobState.completed);
      controller.dispose();
    });

    test('Windows thread-suspend contract via async pause', () async {
      final gateway = _FakeGateway(mode: ExportPauseMode.suspendThreads);
      final controller = await makeController(gateway);
      final result = await controller.enqueueExports([
        request(controller, 'win'),
      ]);
      await _until(() => gateway.runs.length == 1);
      expect(await controller.pauseExportJob(result.jobs.single.id), isTrue);
      expect(gateway.asyncPauses, 1);
      expect(result.jobs.single.state, ExportJobState.paused);
      expect(await controller.resumeExportJob(result.jobs.single.id), isTrue);
      expect(gateway.asyncResumes, 1);
      expect(result.jobs.single.state, ExportJobState.running);
      gateway.runs.first.succeed();
      await _until(() => result.jobs.single.state == ExportJobState.completed);
      controller.dispose();
    });
  });

  group('mobile link choice + recursive relink (1.5)', () {
    test('linked picker import records original, restore resolves', () async {
      final staged = File('${tempDir.path}/staged.mp4')
        ..writeAsBytesSync(List.filled(64, 3));
      final bridge = _FakeBridge([
        PickedMedia(
          path: staged.path,
          mode: core.MediaReferenceMode.linked,
          linkUri: 'content://media/external/video/42',
          displayName: 'holiday.mp4',
        ),
      ], resolvedPath: staged.path);
      final gateway = _FakeGateway();
      final controller = EditorController(
        gateway: gateway,
        nativeBridge: bridge,
        exportBackgroundKeeper: _FakeKeeper(),
      );
      final imported = await controller.importFromPicker(
        gallery: false,
        mode: core.MediaReferenceMode.linked,
      );
      expect(imported, 1);
      expect(bridge.lastMode, core.MediaReferenceMode.linked);
      final asset = controller.project.mediaAssets.single;
      expect(asset.mode, core.MediaReferenceMode.linked);
      expect(asset.uri, 'content://media/external/video/42');
      expect(asset.displayName, 'holiday.mp4');
      expect(controller.hasMissingMedia, isFalse);
      // Project JSON round-trips the link reference.
      final reopened = core.Project.fromJson(
        jsonDecode(jsonEncode(controller.project.toJson()))
            as Map<String, Object?>,
      );
      expect(reopened.mediaAssets.single.uri, asset.uri);
      controller.dispose();

      // Reopen: bin rebuilt by resolving the link.
      final controller2 = EditorController(
        gateway: _FakeGateway(),
        nativeBridge: bridge,
        exportBackgroundKeeper: _FakeKeeper(),
        project: reopened,
      );
      final restore = await controller2.restoreMediaBin();
      expect(restore.restored, 1);
      expect(controller2.hasMissingMedia, isFalse);
      controller2.dispose();

      // Broken link: missing, surfaced for relink.
      final broken = _FakeBridge(const [], resolvedPath: null);
      final controller3 = EditorController(
        gateway: _FakeGateway(),
        nativeBridge: broken,
        exportBackgroundKeeper: _FakeKeeper(),
        project: reopened,
      );
      final restore3 = await controller3.restoreMediaBin();
      expect(restore3.missing, 1);
      expect(controller3.hasMissingMedia, isTrue);
      controller3.dispose();
    });

    test('recursive folder scan finds nested files, cap stated', () async {
      final nested = Directory('${tempDir.path}/a/b/c')
        ..createSync(recursive: true);
      File('${tempDir.path}/top.mp4').writeAsBytesSync([1, 2, 3]);
      File('${nested.path}/deep.mp4').writeAsBytesSync([4, 5, 6]);
      File('${tempDir.path}/a/mid.mp4').writeAsBytesSync([7, 8, 9]);
      final scan = await scanRelinkFolderDetailed(tempDir.path);
      expect(scan.candidates, hasLength(3));
      expect(scan.candidates.any((c) => c.uri.endsWith('deep.mp4')), isTrue);
      expect(scan.truncated, isFalse);
      expect(scan.foldersVisited, greaterThanOrEqualTo(4));
      final capped = await scanRelinkFolderDetailed(tempDir.path, maxFiles: 1);
      expect(capped.candidates, hasLength(1));
      expect(capped.truncated, isTrue);
    });
  });

  group('photo effects in photo mode (3.9)', () {
    test('session effects JSON round-trip, old sessions load', () {
      final session = beauty.PhotoEditSession(
        imageRef: '/tmp/x.png',
        imageWidth: 100,
        imageHeight: 80,
        effects: [
          beauty.PhotoEffectChoice(effectId: 'photo-sepia', strength: 80),
          beauty.PhotoEffectChoice(effectId: 'photo-instant'),
        ],
      );
      final restored = beauty.PhotoEditSession.fromJson(
        jsonDecode(jsonEncode(session.toJson())) as Map<String, Object?>,
      );
      expect(restored.effects, session.effects);
      final legacy = beauty.PhotoEditSession.fromJson({
        'imageRef': '/tmp/x.png',
        'imageWidth': 10,
        'imageHeight': 10,
      });
      expect(legacy.effects, isEmpty);
      expect(photoModeEffects, hasLength(8));
      final sepia = photoEffectColorMatrix('photo-sepia', 1)!;
      expect(sepia[0], closeTo(0.393, 1e-9));
      final duotone = photoEffectColorMatrix('photo-duotone', 1)!;
      expect(duotone[4], 24);
      expect(photoEffectColorMatrix('photo-instant', 1), isNull);
      expect(photoInstantBorder(1).bottom, closeTo(0.17, 1e-9));
    });

    test('exporter renders effects, unknown effect fails closed', () async {
      // 1x1 transparent PNG.
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFElEQVR4nGP4z8DAAMIM////ZwAAHu8E/KPItPcAAAAASUVORK5CYII=',
      );
      final src = File('${tempDir.path}/src.png')..writeAsBytesSync(png);
      final session = beauty.PhotoEditSession(
        imageRef: src.path,
        imageWidth: 2,
        imageHeight: 2,
        effects: [
          beauty.PhotoEffectChoice(effectId: 'photo-sepia', strength: 90),
          beauty.PhotoEffectChoice(effectId: 'photo-instant', strength: 80),
          beauty.PhotoEffectChoice(effectId: 'photo-halftone', strength: 50),
        ],
      );
      final result = await const PhotoExporter().export(
        session: session,
        outputDir: tempDir,
        displayName: 'fx.png',
      );
      expect(result.file.existsSync(), isTrue);
      expect(result.file.lengthSync(), greaterThan(0));
      expect(result.warnings.join(' '), contains('approximation'));

      final bad = beauty.PhotoEditSession(
        imageRef: src.path,
        imageWidth: 2,
        imageHeight: 2,
        effects: [beauty.PhotoEffectChoice(effectId: 'photo-nope')],
      );
      expect(
        () => const PhotoExporter().export(session: bad, outputDir: tempDir),
        throwsA(isA<PhotoExportException>()),
      );
    });
  });

  group('Linux share portal/file-manager (6.13/9.10)', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    Future<ShareResult> shareWith(Object? channelResult) async {
      final file = File('${tempDir.path}/out.mp4')
        ..writeAsBytesSync(List.filled(16, 1));
      const channel = MethodChannel('au.parmtech.tongcut/share');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => channelResult);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      final service = PlatformShareService(
        platform: SharePlatform.linux,
        channel: channel,
        processRunner: (exe, args) async => 1,
        clipboardWriter: (text) async {},
      );
      expect(service.hasNativeShareSheet, isFalse);
      return service.shareFile(file.path);
    }

    test('file manager selected outcome, honestly labelled', () async {
      final result = await shareWith({'outcome': 'fileManager'});
      expect(result.outcome, ShareOutcome.fileManagerShown);
      expect(result.message, contains('no share sheet'));
      expect(result.message, contains('selected'));
    });

    test('portal chooser outcome', () async {
      final result = await shareWith({'outcome': 'portalOpenWith'});
      expect(result.outcome, ShareOutcome.portalOpenWithShown);
      expect(result.message, contains('xdg-desktop-portal'));
    });

    test('portal failure falls back to folder+clipboard', () async {
      final result = await shareWith({'outcome': 'failed'});
      expect(result.outcome, ShareOutcome.fallbackFolderOpened);
      expect(result.message, contains('neither the file'));
    });
  });
}
