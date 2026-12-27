import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';

/// I1 end-to-end flow with a fake FFmpeg gateway: the widget tree,
/// controller, core session, media validation, render graph and
/// export queue are all real; only process execution is faked.
/// test/ffmpeg_integration_test.dart runs the same flow against
/// real FFmpeg with synthetic media.
class FakeGateway extends MediaGateway {
  @override
  String? get exportVideoEncoder => null;

  List<String>? lastExportArgs;
  int frameRequests = 0;

  static String probeJsonFor(String path) => jsonEncode({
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
        'duration': '6.000000',
        'disposition': {'attached_pic': 0},
      },
      {
        'index': 1,
        'codec_name': 'aac',
        'codec_type': 'audio',
        'sample_rate': '48000',
        'channels': 2,
        'duration': '6.000000',
        'disposition': {'attached_pic': 0},
      },
    ],
    'format': {
      'format_name': 'mov,mp4',
      'duration': '6.000000',
      'size': '123456',
    },
  });

  // 1x1 transparent PNG.
  static final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGN48aj8PwAIOANBjJBr7AAAAABJRU5ErkJggg==',
  );

  @override
  Future<String> probeJson(String path) async {
    if (path.endsWith('.txt')) {
      throw MediaGatewayException('ffprobe could not read "$path".');
    }
    return probeJsonFor(path);
  }

  @override
  Future<Uint8List?> extractFrame(
    String path, {
    required Duration at,
    int maxWidth = 480,
  }) async {
    frameRequests++;
    return Uint8List.fromList(png);
  }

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
  Future<EncoderProbeResult> probeEncoders() async => const EncoderProbeResult(
    encoders: {EncoderKind.h264, EncoderKind.aac},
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
    lastExportArgs = args;
    final done = () async {
      onProgress?.call(0.5);
      File(args.last).writeAsBytesSync(List.filled(2048, 7));
      onProgress?.call(1.0);
      return 0;
    }();
    return ExportRun(done, () {});
  }
}

void main() {
  late Directory tempDir;
  late FakeGateway gateway;
  late EditorController controller;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tongcut-i1-test');
    gateway = FakeGateway();
    controller = EditorController(gateway: gateway);
  });

  tearDown(() async {
    controller.dispose();
    await tempDir.delete(recursive: true);
  });

  Future<void> pumpEditor(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: EditorScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'import(sample) → split → trim → reorder → filter → preview → export',
    (tester) async {
      await pumpEditor(tester);
      expect(find.byKey(const Key('media-bin')), findsNothing);

      // Import via the sample-clip button (real import path, fake ffmpeg).
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('sample-button')));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('media-bin')), findsOneWidget);
      expect(controller.mediaBin, hasLength(1));
      expect(controller.videoTrack!.clips, hasLength(1));
      expect(controller.timeline.duration, const Duration(seconds: 6));
      // Preview frame + descriptor from the render graph.
      expect(find.byKey(const Key('preview-frame')), findsOneWidget);
      expect(controller.previewDescriptor, isNotNull);
      expect(
        tester.widget<Text>(find.byKey(const Key('preview-info'))).data,
        contains('graph ${controller.previewDescriptor!.graphHash}'),
      );

      // Split at playhead through the timeline widget.
      final firstClip = controller.videoTrack!.clips.single;
      controller.selectClip(firstClip.id);
      controller.setPlayhead(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('split-button')));
      await tester.pumpAndSettle();
      expect(controller.videoTrack!.clips, hasLength(2));
      expect(
        controller.videoTrack!.clips[0].duration,
        const Duration(seconds: 2),
      );
      expect(
        controller.videoTrack!.clips[1].duration,
        const Duration(seconds: 4),
      );

      // Trim the second clip's end by 1s (controller wiring; the
      // drag gesture itself is covered in timeline_test.dart).
      final second = controller.videoTrack!.clips[1];
      controller.applyTimeline(
        controller.timeline.trimClipEnd(second.id, const Duration(seconds: -1)),
      );
      await tester.pumpAndSettle();
      expect(controller.timeline.duration, const Duration(seconds: 5));

      // Reorder: second clip first.
      controller.applyTimeline(
        controller.timeline.reorderClip(
          controller.videoTrack!.id,
          second.id,
          0,
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.videoTrack!.clips.first.id, second.id);
      expect(controller.videoTrack!.clips.first.start, Duration.zero);

      // Undo/redo through the app bar buttons.
      await tester.tap(find.byKey(const Key('undo-button')));
      await tester.pumpAndSettle();
      expect(controller.videoTrack!.clips.first.id, firstClip.id);
      await tester.tap(find.byKey(const Key('redo-button')));
      await tester.pumpAndSettle();
      expect(controller.videoTrack!.clips.first.id, second.id);

      // Filter on the selected clip reaches preview + export graphs.
      controller.selectClip(second.id);
      controller.setPlayhead(const Duration(seconds: 1));
      controller.setSelectedFilter('vivid');
      await tester.pumpAndSettle();
      final descriptor = controller.previewDescriptor!;
      expect(
        descriptor.nodeSummaries.map((n) => n['type']),
        contains('filterPreset'),
      );
      final plan = planExport(
        project: controller.project,
        bin: controller.binById,
        preset: presetForCanvas(controller.project.canvas),
        tempOutputPath: '${tempDir.path}/out.mp4.part',
      );
      // Preview graph hash == export graph hash for the same clip.
      expect(plan.graphHashes.first, descriptor.graphHash);
      expect(plan.args.join(' '), contains('concat=n=2:v=1:a=1'));
      expect(plan.args.join(' '), contains('colorbalance='));
      expect(plan.args.join(' '), isNot(contains('eq=')));

      // Export through the dialog; file is promoted from .part.
      final outPath = '${tempDir.path}/exported.mp4';
      await tester.tap(find.byKey(const Key('export-button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('export-path-field')),
        outPath,
      );
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('export-confirm')));
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.pumpAndSettle();
      expect(File(outPath).existsSync(), isTrue, reason: controller.status);
      expect(File('$outPath.part').existsSync(), isFalse);
      expect(controller.activeJob!.state, ExportJobState.completed);
      expect(controller.status, contains('Export complete'));
      expect(gateway.lastExportArgs!.last, '$outPath.part');
    },
  );

  testWidgets('import dialog rejects unreadable media honestly', (
    tester,
  ) async {
    await pumpEditor(tester);
    await tester.tap(find.byKey(const Key('import-button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('import-path-field')),
      '/tmp/notes.txt',
    );
    await tester.tap(find.byKey(const Key('import-confirm')));
    await tester.pumpAndSettle();
    expect(controller.mediaBin, isEmpty);
    expect(controller.videoTrack!.clips, isEmpty);
    expect(controller.status, contains('Import failed'));
  });

  test('export planner: gaps, silence, speed, warnings', () async {
    await controller.importFile('/media/a.mp4');
    final clip = controller.videoTrack!.clips.single;
    // Move clip to 2s (gap before it), speed 2x via model edit.
    var timeline = controller.timeline.moveClip(
      clip.id,
      const Duration(seconds: 2),
    );
    timeline = timeline.setClipSpeed(clip.id, 2.0);
    controller.applyTimeline(timeline);
    // A text clip: J1 composites it with drawtext (no warning).
    controller.applyTimeline(
      controller.timeline.addClip(
        'track-text',
        core.Clip(
          id: 'title-1',
          start: Duration.zero,
          duration: const Duration(seconds: 2),
          label: 'Title',
          text: 'Title',
        ),
      ),
    );
    final plan = planExport(
      project: controller.project,
      bin: controller.binById,
      preset: presetForCanvas(controller.project.canvas),
      tempOutputPath: '/tmp/x.mp4.part',
    );
    final joined = plan.args.join(' ');
    expect(joined, contains('color=c=0x000000')); // gap = canvas bg colour
    expect(joined, contains('anullsrc')); // gap silence
    expect(joined, contains('concat=n=2:v=1:a=1'));
    expect(joined, contains('setpts=(PTS-STARTPTS)/2'));
    expect(joined, contains('atempo=2'));
    expect(joined, contains('drawtext='));
    expect(joined, contains("text='Title'"));
    expect(plan.compositedClipIds, contains('title-1'));
    expect(plan.warnings.join(' '), isNot(contains('Text track')));
    expect(plan.duration, const Duration(seconds: 5));
  });

  test('export with empty timeline fails honestly, no job created', () async {
    final ok = await controller.exportTo(
      finalOutputPath: '${tempDir.path}/empty.mp4',
    );
    expect(ok, isFalse);
    expect(controller.status, contains('Nothing to export'));
    expect(File('${tempDir.path}/empty.mp4').existsSync(), isFalse);
  });

  test('playback advances playhead and pauses at end', () async {
    await controller.importFile('/media/a.mp4');
    controller.play();
    expect(controller.playing, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(controller.playhead, greaterThan(Duration.zero));
    controller.pause();
    expect(controller.playing, isFalse);
  });
}
