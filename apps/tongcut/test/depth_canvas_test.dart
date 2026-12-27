import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/canvas_sheet.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_render/tongcut_render.dart';

/// Canvas depth (burn-down slice 1): crop/rotate/flip/zoom-pan,
/// background colour/blur/image, frame border, original/custom
/// ratio — undoable model -> shared preview/export graph ->
/// real-FFmpeg synthetic pixel proof. Device behaviour NOT RUN.
class _FakeGateway extends MediaGateway {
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
        'duration': '6.000000',
        'disposition': {'attached_pic': 0},
      },
    ],
    'format': {'format_name': 'mov,mp4', 'duration': '6.000000'},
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
    final done = () async {
      File(args.last).writeAsBytesSync(List.filled(2048, 7));
      onProgress?.call(1.0);
      return 0;
    }();
    return ExportRun(done, () {});
  }
}

media.ProbedMediaAsset _asset(String uri) => media.FfprobeParser.parseAsset(
  jsonEncode({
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
    ],
    'format': {'format_name': 'mov,mp4', 'duration': '2.000000'},
  }),
  id: 'base',
  uri: uri,
  importedAt: DateTime.utc(2026),
);

core.Project _project(core.CanvasSettings canvas) {
  final now = DateTime.utc(2026);
  return core.Project(
    id: 'canvas-depth',
    name: 'Canvas depth',
    canvas: canvas,
    fps: 30,
    timeline: core.Timeline(
      tracks: [
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          name: 'Video',
          clips: [
            core.Clip(
              id: 'base1',
              start: Duration.zero,
              duration: const Duration(seconds: 2),
              mediaId: 'base',
              label: 'Base',
            ),
          ],
        ),
      ],
    ),
    createdAt: now,
    modifiedAt: now,
  );
}

ExportPlan _plan(
  core.CanvasSettings canvas,
  String sourcePath,
  String outPath, {
  String? encoder,
}) => planExport(
  project: _project(canvas),
  bin: {'base': _asset(sourcePath)},
  preset: ExportPreset(
    id: 'canvas-test',
    label: '${canvas.width}x${canvas.height}',
    size: PlatformSize.landscape169,
    fps: 30,
    widthOverride: canvas.width,
    heightOverride: canvas.height,
  ),
  tempOutputPath: outPath,
  videoEncoder: encoder,
);

String get _ffmpeg => Platform.environment['TONGCUT_FFMPEG'] ?? 'ffmpeg';

String? _h264Encoder() {
  try {
    final enc = Process.runSync(_ffmpeg, ['-hide_banner', '-encoders']);
    if (enc.exitCode != 0) return null;
    final out = enc.stdout.toString();
    for (final name in ['libopenh264', 'libx264']) {
      if (out.contains(name)) return name;
    }
    return null;
  } catch (_) {
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('model: undoable + round-trip + sheet', () {
    late EditorController controller;
    setUp(() => controller = EditorController(gateway: _FakeGateway()));
    tearDown(() => controller.dispose());

    test('canvas depth undo/redo and .tongcut round-trip', () async {
      await controller.importFile('/media/clip.mp4');
      controller.updateCanvas(
        'Canvas crop',
        (c) => c.copyWith(
          cropLeft: 0.25,
          flipVertical: true,
          backgroundKind: core.CanvasBackgroundKind.blur,
          frameStyle: core.CanvasFrameStyle.solid,
          frameWidthFraction: 0.02,
        ),
      );
      expect(controller.project.canvas.cropLeft, 0.25);
      final format = core.TongcutFormat();
      final restored = format.decodeString(
        format.encodeToString(controller.project),
      );
      expect(restored.canvas, controller.project.canvas);
      controller.undo();
      expect(controller.project.canvas.cropLeft, 0);
      expect(controller.project.canvas.isPlain, isTrue);
      controller.redo();
      expect(controller.project.canvas.cropLeft, 0.25);
      // Ratio change preserves depth.
      controller.setCanvasRatio(core.CanvasSettings.square1x1());
      expect(controller.project.canvas.width, 1080);
      expect(controller.project.canvas.cropLeft, 0.25);
      // Original matches the imported clip (320x240 fake probe).
      expect(controller.setCanvasOriginal(), isTrue);
      expect(controller.project.canvas.width, 320);
      expect(controller.project.canvas.ratio, core.CanvasRatio.original);
      controller.setCanvasCustom(720, 720);
      expect(controller.project.canvas.ratio, core.CanvasRatio.custom);
      controller.resetCanvasDepth();
      expect(controller.project.canvas.isPlain, isTrue);
      expect(controller.project.canvas.width, 720);
    });

    test('missing background image is refused, not substituted', () {
      expect(controller.setCanvasBackgroundImage('/nope/bg.png'), isFalse);
      expect(
        controller.project.canvas.backgroundKind,
        core.CanvasBackgroundKind.colour,
      );
      expect(
        () => _plan(
          core.CanvasSettings(
            width: 320,
            height: 240,
            backgroundKind: core.CanvasBackgroundKind.image,
            backgroundImagePath: '/nope/bg.png',
          ),
          '/media/base.mp4',
          '/tmp/canvas-missing.mp4.part',
        ),
        throwsStateError,
      );
    });

    testWidgets('canvas sheet controls write undoable state', (tester) async {
      await controller.importFile('/media/clip.mp4');
      tester.view.physicalSize = const Size(900, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: Scaffold(body: CanvasSheet(controller: controller)),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('canvas-sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('canvas-flip-h')));
      await tester.pump();
      expect(controller.project.canvas.flipHorizontal, isTrue);
      await tester.ensureVisible(find.byKey(const Key('canvas-bg-blur')));
      await tester.tap(find.byKey(const Key('canvas-bg-blur')));
      await tester.pump();
      expect(
        controller.project.canvas.backgroundKind,
        core.CanvasBackgroundKind.blur,
      );
      await tester.ensureVisible(find.byKey(const Key('canvas-frame-solid')));
      await tester.tap(find.byKey(const Key('canvas-frame-solid')));
      await tester.pump();
      expect(controller.project.canvas.hasFrame, isTrue);
      controller.undo();
      expect(controller.project.canvas.hasFrame, isFalse);
    });
  });

  group('preview = export graph', () {
    test('descriptor hash + filter sequence match export compile', () {
      final canvas = core.CanvasSettings(
        width: 240,
        height: 320,
        cropLeft: 0.1,
        rotationDegrees: 8,
        flipHorizontal: true,
        backgroundKind: core.CanvasBackgroundKind.blur,
        frameStyle: core.CanvasFrameStyle.double,
        frameWidthFraction: 0.02,
      );
      final project = _project(canvas);
      final graph = graphForClip(
        project: project,
        clip: project.timeline.tracks.single.clips.single,
        asset: _asset('/media/base.mp4'),
        canvasWidth: 240,
        canvasHeight: 320,
      );
      final preview = buildPreviewDescriptor(graph, proxyScale: 0.5);
      final plan = _plan(canvas, '/media/base.mp4', '/tmp/canvas.mp4.part');
      expect(plan.graphHashes.single, preview.graphHash);
      final exportCompiled = compileGraph(graph, const RenderTarget(240, 320));
      expect(preview.compiled.filterSequence, exportCompiled.filterSequence);
      final filter = plan.args[plan.args.indexOf('-filter_complex') + 1];
      expect(filter, contains('gblur=sigma='));
      expect(filter, contains('drawbox='));
      // Preview layers name the canvas stage.
      expect(
        previewLayersAt(project, Duration.zero).single.detail,
        contains('canvas'),
      );
    });
  });

  group('real FFmpeg synthetic export (pixels)', () {
    late Directory dir;
    late String source;
    late String bgImage;
    final encoder = _h264Encoder();

    setUpAll(() async {
      dir = await Directory.systemTemp.createTemp('tongcut-canvas-');
      if (encoder == null) return; // pixel tests skip below
      source = '${dir.path}/quadrants.mp4';
      // 320x240 quadrants: TL red, TR green, BL blue, BR yellow.
      // drawbox only: the pinned LGPL FFmpeg filter allowlist has
      // no hstack/vstack.
      var r = await Process.run(_ffmpeg, [
        '-v',
        'error',
        '-y',
        '-f',
        'lavfi',
        '-i',
        'color=c=red:s=320x240:r=30:d=1',
        '-vf',
        'drawbox=x=160:y=0:w=160:h=120:color=green:t=fill,'
            'drawbox=x=0:y=120:w=160:h=120:color=blue:t=fill,'
            'drawbox=x=160:y=120:w=160:h=120:color=yellow:t=fill,'
            'format=yuv420p',
        '-c:v',
        encoder,
        source,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      bgImage = '${dir.path}/bg.png';
      r = await Process.run(_ffmpeg, [
        '-v',
        'error',
        '-y',
        '-f',
        'lavfi',
        '-i',
        'color=c=magenta:s=64x64:d=1',
        '-frames:v',
        '1',
        bgImage,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    });

    tearDownAll(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    Future<List<int>> exportPixels(
      String name,
      core.CanvasSettings canvas,
    ) async {
      final out = '${dir.path}/$name.mp4';
      final plan = _plan(canvas, source, out, encoder: encoder);
      final run = await Process.run(_ffmpeg, plan.args);
      expect(run.exitCode, 0, reason: '${run.stderr}');
      // PNG via image2: the pinned LGPL build has no rawvideo
      // muxer (allowlist); image2 is the proven frame route.
      final frame = await Process.run(_ffmpeg, [
        '-v',
        'error',
        '-ss',
        '0.2',
        '-i',
        out,
        '-frames:v',
        '1',
        '-f',
        'image2',
        '-vcodec',
        'png',
        '-',
      ], stdoutEncoding: null);
      expect(frame.exitCode, 0, reason: '${frame.stderr}');
      final codec = await ui.instantiateImageCodec(
        Uint8List.fromList(frame.stdout as List<int>),
      );
      final image = (await codec.getNextFrame()).image;
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final bytes = data!.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      image.dispose();
      codec.dispose();
      return bytes;
    }

    List<int> px(List<int> raw, int w, int x, int y) {
      final i = (y * w + x) * 4;
      return raw.sublist(i, i + 3);
    }

    void expectColour(List<int> actual, String name) {
      final (r, g, b) = (actual[0], actual[1], actual[2]);
      final ok = switch (name) {
        'red' => r > 180 && g < 90 && b < 90,
        'green' => g > 120 && r < 110 && b < 110,
        'blue' => b > 180 && r < 90 && g < 90,
        'yellow' => r > 180 && g > 180 && b < 90,
        'magenta' => r > 180 && b > 180 && g < 90,
        'white' => r > 220 && g > 220 && b > 220,
        _ => false,
      };
      expect(ok, isTrue, reason: 'expected $name, got $actual');
    }

    test('crop + flipV: right half, vertically flipped', () async {
      final raw = await exportPixels(
        'crop-flip',
        core.CanvasSettings(
          width: 160,
          height: 240,
          cropLeft: 0.5,
          flipVertical: true,
        ),
      );
      expectColour(px(raw, 160, 80, 30), 'yellow');
      expectColour(px(raw, 160, 80, 210), 'green');
    }, skip: encoder == null ? 'no H.264 encoder on this host' : false);

    test('quarter-turn clockwise: blue moves to top-left', () async {
      final raw = await exportPixels(
        'rotate',
        core.CanvasSettings(width: 240, height: 320, rotationQuarterTurns: 1),
      );
      expectColour(px(raw, 240, 40, 40), 'blue');
      expectColour(px(raw, 240, 200, 40), 'red');
      expectColour(px(raw, 240, 40, 280), 'yellow');
    }, skip: encoder == null ? 'no H.264 encoder on this host' : false);

    test('colour background + solid frame border', () async {
      final raw = await exportPixels(
        'bg-frame',
        core.CanvasSettings(
          width: 320,
          height: 320,
          backgroundColorArgb: 0xFFFF00FF,
          frameStyle: core.CanvasFrameStyle.solid,
          frameWidthFraction: 0.05,
          frameColorArgb: 0xFFFFFFFF,
        ),
      );
      expectColour(px(raw, 320, 4, 4), 'white');
      expectColour(px(raw, 320, 160, 24), 'magenta');
      expectColour(px(raw, 320, 80, 100), 'red');
    }, skip: encoder == null ? 'no H.264 encoder on this host' : false);

    test('blur background fills around a shrunk foreground', () async {
      final raw = await exportPixels(
        'bg-blur',
        core.CanvasSettings(
          width: 320,
          height: 320,
          backgroundKind: core.CanvasBackgroundKind.blur,
          backgroundBlurSigma: 24,
          zoom: 0.5,
        ),
      );
      // Corner is blurred source (red quadrant), not black/colour.
      final corner = px(raw, 320, 12, 12);
      expect(corner[0], greaterThan(120), reason: 'corner $corner');
      expect(corner[0], greaterThan(corner[2] + 40), reason: '$corner');
      expectColour(px(raw, 320, 130, 130), 'red');
    }, skip: encoder == null ? 'no H.264 encoder on this host' : false);

    test('image background fills around a shrunk foreground', () async {
      final raw = await exportPixels(
        'bg-image',
        core.CanvasSettings(
          width: 320,
          height: 320,
          backgroundKind: core.CanvasBackgroundKind.image,
          backgroundImagePath: bgImage,
          zoom: 0.5,
        ),
      );
      expectColour(px(raw, 320, 12, 12), 'magenta');
      expectColour(px(raw, 320, 130, 130), 'red');
    }, skip: encoder == null ? 'no H.264 encoder on this host' : false);

    test('fine rotation + zoom/pan export runs and centres', () async {
      final raw = await exportPixels(
        'fine',
        core.CanvasSettings(
          width: 320,
          height: 320,
          rotationDegrees: 20,
          zoom: 1.1,
          panX: 0.05,
          backgroundColorArgb: 0xFF000000,
        ),
      );
      // Centre stays inside the picture (not background black).
      final centre = px(raw, 320, 160, 160);
      expect(
        centre[0] + centre[1] + centre[2],
        greaterThan(120),
        reason: 'centre $centre',
      );
    }, skip: encoder == null ? 'no H.264 encoder on this host' : false);
  });
}
