import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/colour_grade.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_render/tongcut_render.dart';

/// N4a colour wiring: tongcut_colour grade (adjustment/HSL/curves/
/// LUT) stored on the clip, compiled into the shared preview/export
/// graph, Filters/Adjust sheet UI, bundled + imported LUT handling,
/// and a real-FFmpeg synthetic export when an encoder is present.
class _FakeGateway extends MediaGateway {
  @override
  String? get exportVideoEncoder => null;

  static final png = base64Decode(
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
    'format': {'format_name': 'mov,mp4', 'duration': '6.000000'},
  });

  @override
  Future<Uint8List?> extractFrame(
    String path, {
    required Duration at,
    int maxWidth = 480,
  }) async => Uint8List.fromList(png);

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

media.ProbedMediaAsset _asset(String id, String uri) =>
    media.FfprobeParser.parseAsset(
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
            'duration': '4.000000',
            'disposition': {'attached_pic': 0},
          },
          {
            'index': 1,
            'codec_name': 'aac',
            'codec_type': 'audio',
            'sample_rate': '48000',
            'channels': 2,
            'duration': '4.000000',
            'disposition': {'attached_pic': 0},
          },
        ],
        'format': {'format_name': 'mov,mp4', 'duration': '4.000000'},
      }),
      id: id,
      uri: uri,
      importedAt: DateTime.utc(2026),
    );

ColourGradeNode _grade({String? lutPath, double lutIntensity = 1}) =>
    ColourGradeNode(
      adjustment: colour.ColourAdjustment(
        brightness: 15,
        contrast: 10,
        saturation: 20,
        exposure: 10,
        temperature: 20,
        vignette: 30,
        grain: 10,
      ),
      hsl: colour.HslAdjustments({
        colour.HueBand.red: colour.HslBandAdjustment(saturation: 40),
        colour.HueBand.cyan: colour.HslBandAdjustment(hue: -20),
      }),
      curves: colour.CurveSet(
        master: colour.ToneCurve([
          colour.CurvePoint(0, 0),
          colour.CurvePoint(0.5, 0.58),
          colour.CurvePoint(1, 1),
        ]),
        blue: colour.ToneCurve([
          colour.CurvePoint(0, 0.05),
          colour.CurvePoint(1, 0.95),
        ]),
      ),
      lutPath: lutPath,
      lutName: lutPath == null ? null : 'Test LUT',
      lutIntensity: lutIntensity,
    );

core.Project _project(Map<String, Object?> properties) {
  final now = DateTime.utc(2026);
  return core.Project(
    id: 'n4a',
    name: 'N4a colour',
    canvas: core.CanvasSettings(width: 320, height: 240),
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
              duration: const Duration(seconds: 4),
              mediaId: 'base',
              label: 'Base',
              properties: properties,
            ),
          ],
        ),
      ],
    ),
    createdAt: now,
    modifiedAt: now,
  );
}

ExportPreset _preset() => ExportPreset(
  id: 'n4a-test',
  label: '320x240',
  size: PlatformSize.landscape169,
  fps: 30,
  widthOverride: 320,
  heightOverride: 240,
);

String? _h264Encoder() {
  try {
    final enc = Process.runSync('ffmpeg', ['-hide_banner', '-encoders']);
    if (enc.exitCode != 0) return null;
    if (Process.runSync('ffprobe', ['-version']).exitCode != 0) return null;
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

  group('grade storage + controller', () {
    late EditorController controller;
    setUp(() => controller = EditorController(gateway: _FakeGateway()));
    tearDown(() => controller.dispose());

    test('set grade undoable, identity clears, JSON round-trips', () async {
      await controller.importFile('/media/clip.mp4');
      final clip = controller.videoTrack!.clips.single;
      controller.selectClip(clip.id);
      controller.setSelectedColourGrade(_grade());
      var updated = controller.timeline.clipById(clip.id)!;
      expect(updated.properties.containsKey(colourGradeProperty), isTrue);
      expect(controller.selectedColourGrade, _grade());
      // Project format round-trip keeps the grade.
      final restored = core.Project.fromJson(controller.project.toJson());
      expect(colourGradeForClip(restored.timeline.clipById(clip.id)), _grade());
      controller.undo();
      expect(controller.selectedColourGrade.isIdentity, isTrue);
      controller.redo();
      expect(controller.selectedColourGrade, _grade());
      controller.setSelectedColourGrade(ColourGradeNode());
      updated = controller.timeline.clipById(clip.id)!;
      expect(updated.properties.containsKey(colourGradeProperty), isFalse);
    });

    test('unreadable grade fails closed in editor, refuses export', () {
      final project = _project({
        colourGradeProperty: {'adjustment': 'nope'},
      });
      expect(
        () => planExport(
          project: project,
          bin: {'base': _asset('base', '/media/base.mp4')},
          preset: _preset(),
          tempOutputPath: '/tmp/n4a.mp4.part',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('unreadable'),
          ),
        ),
      );
    });
  });

  group('export planner grade chain', () {
    test('adjustment/HSL/curves/LUT in filtergraph, preview graph same', () {
      final dir = Directory.systemTemp.createTempSync('n4a-lut');
      addTearDown(() => dir.deleteSync(recursive: true));
      final lutFile = File('${dir.path}/test.cube')
        ..writeAsStringSync(
          File('../../assets/starter/luts/lut-matte-lemon.cube')
              .readAsStringSync(),
        );
      final grade = _grade(lutPath: lutFile.path, lutIntensity: 0.6);
      final project = _project({colourGradeProperty: grade.toJson()});
      final plan = planExport(
        project: project,
        bin: {'base': _asset('base', '/media/base.mp4')},
        preset: _preset(),
        tempOutputPath: '/tmp/n4a.mp4.part',
      );
      final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
      for (final name in [
        'exposure=',
        'colorbalance=',
        'colortemperature=',
        'vignette=',
        'noise=',
        'huesaturation=colors=r',
        'huesaturation=colors=c',
        "curves=master='0/0 0.5/0.58 1/1':blue='0/0.05 1/0.95'",
        'lut3d=file=${lutFile.path}',
        'blend=all_mode=normal:all_opacity=0.6',
      ]) {
        expect(graph, contains(name), reason: name);
      }
      // Preview graph is the same graph: grade node present, hash
      // matches the export plan hash. Grain previews live as
      // hash noise at the measured amplitude; without the parsed
      // LUT supplied the program refuses (never ungraded), with
      // it the grade bakes into the live shader.
      final clip = project.timeline.tracks.single.clips.single;
      final previewGraph = graphForClip(
        project: project,
        clip: clip,
        asset: _asset('base', '/media/base.mp4'),
        canvasWidth: 320,
        canvasHeight: 240,
      );
      expect(previewGraph.graphHash, plan.graphHashes.single);
      expect(previewGraph.nodes.whereType<ColourGradeNode>(), hasLength(1));
      final missing = buildGpuPreviewProgram(previewGraph);
      expect(missing.supported, isFalse);
      expect(missing.unsupportedReasons.join(' '), contains('LUT'));
      final program = buildGpuPreviewProgram(
        previewGraph,
        lutsByPath: {
          lutFile.path: colour.CubeLut.parse(lutFile.readAsStringSync()),
        },
      );
      expect(
        program.supported,
        isTrue,
        reason: '${program.unsupportedReasons}',
      );
      expect(program.preLut, isNotNull);
      expect(program.preGrainAmplitude, greaterThan(0));
      expect(
        decideGpuFallback(
          program: program,
          shaderLoaded: true,
          hasSourceFrame: true,
        ).path,
        GpuPreviewPath.gpuShader,
      );
    });

    test('missing LUT file refuses export honestly', () {
      final grade = _grade(lutPath: '/nonexistent/gone.cube');
      expect(
        () => planExport(
          project: _project({colourGradeProperty: grade.toJson()}),
          bin: {'base': _asset('base', '/media/base.mp4')},
          preset: _preset(),
          tempOutputPath: '/tmp/n4a.mp4.part',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('is missing'),
          ),
        ),
      );
    });
  });

  group('LUT import + bundled pack', () {
    test('bundled LUT assets byte-identical to starter pack, parse', () async {
      for (final bundled in bundledLuts) {
        final data = await rootBundle.load(bundled.assetPath);
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        final canonical = File('../../assets/starter/luts/${bundled.fileName}')
            .readAsBytesSync();
        expect(bytes, canonical, reason: bundled.fileName);
        final lut = colour.CubeLut.parse(utf8.decode(bytes));
        expect(lut.size, 9);
      }
    });

    test('import validates, copies, rejects malformed', () async {
      final dir = Directory.systemTemp.createTempSync('n4a-import');
      addTearDown(() => dir.deleteSync(recursive: true));
      final good = File('${dir.path}/my look.cube')
        ..writeAsStringSync(
          'TITLE "My Look"\nLUT_3D_SIZE 2\n'
          '0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n',
        );
      final installed = await importLutFile(good.path, lutsDirectory: dir);
      expect(installed.name, 'My Look');
      expect(File(installed.path).existsSync(), isTrue);
      expect(installed.path, isNot(good.path));

      final bad = File('${dir.path}/bad.cube')
        ..writeAsStringSync('LUT_3D_SIZE 2\n0 0 0\n');
      await expectLater(
        importLutFile(bad.path, lutsDirectory: dir),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        importLutFile('${dir.path}/missing.cube', lutsDirectory: dir),
        throwsA(isA<FileSystemException>()),
      );
    });
  });

  group('Filters/Adjust sheet UI', () {
    Future<EditorController> pumpEditor(WidgetTester tester) async {
      final controller = EditorController(gateway: _FakeGateway());
      addTearDown(controller.dispose);
      await tester.runAsync(() => controller.importFile('/media/clip.mp4'));
      controller.selectClip(controller.videoTrack!.clips.single.id);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: EditorScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Filters'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('colour-sheet')), findsOneWidget);
      return controller;
    }

    testWidgets('presets, adjust slider, HSL, curves, LUT tabs commit', (
      tester,
    ) async {
      final controller = await pumpEditor(tester);
      // Preset still works with the original keys.
      await tester.tap(find.byKey(const Key('filter-vivid')));
      await tester.pumpAndSettle();
      expect(controller.selectedClip!.properties['filter'], 'vivid');

      // Adjust: drag brightness slider, commits on release.
      await tester.tap(find.byKey(const Key('colour-tab-adjust')));
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(const Key('adjust-brightness')),
        const Offset(60, 0),
      );
      await tester.pumpAndSettle();
      expect(
        controller.selectedColourGrade.adjustment.brightness,
        greaterThan(0),
      );

      // HSL: blue band saturation.
      await tester.tap(find.byKey(const Key('colour-tab-hsl')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('hsl-band-blue')));
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(const Key('hsl-saturation')),
        const Offset(60, 0),
      );
      await tester.pumpAndSettle();
      expect(
        controller.selectedColourGrade.hsl[colour.HueBand.blue].saturation,
        greaterThan(0),
      );

      // Curves: drag the middle point up.
      await tester.tap(find.byKey(const Key('colour-tab-curves')));
      await tester.pumpAndSettle();
      final editor = find.byKey(const Key('curve-editor'));
      expect(editor, findsOneWidget);
      final gesture = await tester.startGesture(tester.getCenter(editor));
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump();
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(controller.selectedColourGrade.curves.isIdentity, isFalse);

      // LUT: malformed import rejected, message shown, no LUT stored.
      await tester.tap(find.byKey(const Key('colour-tab-lut')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('lut-import-path')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('lut-import-path')),
        '/nonexistent/nope.cube',
      );
      await tester.ensureVisible(find.byKey(const Key('lut-import')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('lut-import')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('lut-message')), findsOneWidget);
      expect(controller.selectedColourGrade.lutPath, isNull);
      expect(controller.status, contains('LUT import rejected'));
    });
  });

  test(
    'synthetic graded export (real FFmpeg, ffprobe + pixels)',
    () async {
      final dir = Directory.systemTemp.createTempSync('n4a-export');
      addTearDown(() => dir.deleteSync(recursive: true));
      final src = '${dir.path}/src.mp4';
      var r = await Process.run('ffmpeg', [
        '-y',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'color=c=0x804020:s=320x240:r=30:d=2',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:d=2',
        '-shortest',
        '-c:v',
        _h264Encoder()!,
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        src,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final lutFile = File('${dir.path}/look.cube')
        ..writeAsStringSync(
          File('../../assets/starter/luts/lut-matte-lemon.cube')
              .readAsStringSync(),
        );
      final grade = _grade(lutPath: lutFile.path, lutIntensity: 0.7);
      final out = '${dir.path}/out.mp4';
      final plan = planExport(
        project: _project({colourGradeProperty: grade.toJson()}),
        bin: {'base': _asset('base', src)},
        preset: _preset(),
        tempOutputPath: out,
        videoEncoder: _h264Encoder(),
      );
      r = await Process.run('ffmpeg', plan.args);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final probe = await Process.run('ffprobe', [
        '-v',
        'error',
        '-select_streams',
        'v:0',
        '-show_entries',
        'stream=width,height,codec_name',
        '-of',
        'csv=p=0',
        out,
      ]);
      expect(probe.stdout.toString(), contains('320,240'));
      // Graded frame differs from the flat source colour.
      final frame = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-i',
        out,
        '-frames:v',
        '1',
        '-f',
        'rawvideo',
        '-pix_fmt',
        'rgb24',
        '-',
      ], stdoutEncoding: null);
      final bytes = frame.stdout as List<int>;
      expect(bytes.length, greaterThanOrEqualTo(320 * 240 * 3));
      final centre = (120 * 320 + 160) * 3;
      final rgb = bytes.sublist(centre, centre + 3);
      expect(rgb, isNot(equals([0x80, 0x40, 0x20])), reason: 'graded $rgb');
    },
    skip: _h264Encoder() != null ? false : 'no H.264 encoder / ffprobe on PATH',
  );
}
