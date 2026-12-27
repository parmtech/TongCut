import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/adjustment_layer.dart';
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

/// Colour wheels + adjustment layers wiring: lift/gamma/gain
/// wheels on the shared grade node, timed adjustment-layer clips
/// grading every track below them (split/blend at true opacity,
/// gated to the layer range), undoable controller writes,
/// preview parity (layers list + CPU stage + graph-still
/// fragment), Filters sheet Wheels/Layers tabs, and real-FFmpeg
/// pixel proof (wheel direction, layer range gating, opacity
/// mix, overlay-below grading).

class _FakeGateway extends MediaGateway {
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

ColourGradeNode _wheelGrade() => ColourGradeNode(
  wheels: colour.ColourWheels(
    lift: colour.ColourWheel(x: 1),
    gamma: colour.ColourWheel(y: 0.5),
    gain: colour.ColourWheel(x: -0.5, luminance: 0.2),
    preserveLightness: false,
  ),
);

core.Clip _baseClip({Map<String, Object?> properties = const {}}) => core.Clip(
  id: 'base1',
  start: Duration.zero,
  duration: const Duration(seconds: 4),
  mediaId: 'base',
  label: 'Base',
  properties: properties,
);

core.Clip _layerClip(
  AdjustmentLayerSettings settings, {
  Duration start = const Duration(seconds: 1),
  Duration duration = const Duration(seconds: 2),
  String id = 'adj1',
}) => core.Clip(
  id: id,
  start: start,
  duration: duration,
  label: 'Adjustment layer',
  properties: {adjustmentLayerProperty: settings.toJson()},
);

core.Project _project(List<core.Track> tracks) {
  final now = DateTime.utc(2026);
  return core.Project(
    id: 'wheels-layers',
    name: 'Wheels + layers',
    canvas: core.CanvasSettings(width: 320, height: 240),
    fps: 30,
    timeline: core.Timeline(tracks: tracks),
    createdAt: now,
    modifiedAt: now,
  );
}

core.Track _videoTrack([core.Clip? clip]) => core.Track(
  id: 'v',
  type: core.TrackType.video,
  name: 'Video',
  clips: [clip ?? _baseClip()],
);

core.Track _adjustmentTrack(core.Clip clip) => core.Track(
  id: 'adj',
  type: core.TrackType.effect,
  name: 'Adjustment',
  clips: [clip],
);

ExportPreset _preset() => ExportPreset(
  id: 'wheels-test',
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

  group('adjustment layer model', () {
    test('settings JSON round-trips, validates, no-op rules', () {
      final settings = AdjustmentLayerSettings(
        opacity: 0.6,
        grade: _wheelGrade(),
      );
      final restored = AdjustmentLayerSettings.fromJson(settings.toJson());
      expect(restored, settings);
      expect(settings.isNoOp, isFalse);
      expect(AdjustmentLayerSettings(grade: ColourGradeNode()).isNoOp, isTrue);
      expect(settings.copyWith(enabled: false).isNoOp, isTrue);
      expect(settings.copyWith(opacity: 0).isNoOp, isTrue);
      expect(
        () => AdjustmentLayerSettings.fromJson({'opacity': 1.5}),
        throwsFormatException,
      );
      expect(
        () => AdjustmentLayerSettings.fromJson({'enabled': 'yes'}),
        throwsFormatException,
      );
      expect(
        () => adjustmentLayerForClip(
          _baseClip(properties: {adjustmentLayerProperty: 'nope'}),
        ),
        throwsFormatException,
      );
      expect(isAdjustmentClip(_baseClip()), isFalse);
      expect(adjustmentLayerForClip(_baseClip()), isNull);
    });

    test('export chains: split/blend, opacity inverted, gated', () {
      final chains = adjustmentExportChains(
        AdjustmentLayerSettings(opacity: 0.25, grade: _wheelGrade()),
        inputLabel: 'vbase',
        outputLabel: 'vc0',
        scratchPrefix: 'adj0',
        startSeconds: 1,
        endSeconds: 3,
      );
      final graph = chains.join(';');
      expect(graph, contains('[vbase]split=2[adj0orig][adj0gin]'));
      expect(graph, contains('colorbalance=rs=0.5'));
      // Original on top, opacity inverted: blend passes its top
      // input when enable is off, so outside 1..3s the frame is
      // exactly the ungraded composite.
      expect(
        graph,
        contains(
          "[adj0orig][adj0gout]blend=all_mode=normal:"
          "all_opacity=0.75:enable='between(t,1,3)'[vc0]",
        ),
      );
      expect(
        adjustmentExportChains(
          AdjustmentLayerSettings(grade: ColourGradeNode()),
          inputLabel: 'a',
          outputLabel: 'b',
          scratchPrefix: 'x',
          startSeconds: 0,
          endSeconds: 1,
        ),
        isEmpty,
      );
    });
  });

  group('controller wiring (undoable)', () {
    late EditorController controller;
    setUp(() => controller = EditorController(gateway: _FakeGateway()));
    tearDown(() => controller.dispose());

    test('wheels on clip grade undo/redo + project round-trip', () async {
      await controller.importFile('/media/clip.mp4');
      final clip = controller.videoTrack!.clips.single;
      controller.selectClip(clip.id);
      controller.setSelectedColourGrade(_wheelGrade());
      expect(controller.selectedColourGrade, _wheelGrade());
      final restored = core.Project.fromJson(controller.project.toJson());
      expect(
        colourGradeForClip(restored.timeline.clipById(clip.id)),
        _wheelGrade(),
      );
      controller.undo();
      expect(controller.selectedColourGrade.isIdentity, isTrue);
      controller.redo();
      expect(controller.selectedColourGrade.wheels.lift.x, 1);
    });

    test('add layer, grade/opacity/enable edits, undo', () async {
      await controller.importFile('/media/clip.mp4');
      final base = controller.videoTrack!.clips.single;
      controller.selectClip(base.id);
      controller.setSelectedColourGrade(_wheelGrade());
      final layer = controller.addAdjustmentLayerClip();
      // Layer inherits the selected clip grade; track appended on
      // top so it grades everything below it.
      expect(controller.selectedClipId, layer.id);
      expect(controller.selectedIsAdjustment, isTrue);
      expect(controller.selectedColourGrade, _wheelGrade());
      expect(controller.timeline.tracks.last.name, 'Adjustment');
      expect(controller.adjustmentClips, hasLength(1));
      // Grade tabs edit the layer, preserving opacity/enabled.
      controller.setSelectedAdjustmentLayer(opacity: 0.5);
      final newGrade = ColourGradeNode(
        adjustment: colour.ColourAdjustment(saturation: 40),
      );
      controller.setSelectedColourGrade(newGrade);
      expect(controller.selectedColourGrade, newGrade);
      expect(controller.selectedAdjustmentLayer!.opacity, 0.5);
      controller.setSelectedAdjustmentLayer(enabled: false);
      expect(controller.selectedAdjustmentLayer!.enabled, isFalse);
      controller.undo();
      expect(controller.selectedAdjustmentLayer!.enabled, isTrue);
      // Identity grade clears the grade but keeps the layer clip.
      controller.setSelectedColourGrade(ColourGradeNode());
      expect(controller.selectedAdjustmentLayer!.grade.isIdentity, isTrue);
      expect(controller.timeline.clipById(layer.id), isNotNull);
      // Project format round-trips the layer.
      final restored = core.Project.fromJson(controller.project.toJson());
      final restoredLayer = restored.timeline.clipById(layer.id)!;
      expect(isAdjustmentClip(restoredLayer), isTrue);
      expect(adjustmentLayerForClip(restoredLayer)!.opacity, 0.5);
    });

    test('second layer lands after the first on the same track', () async {
      await controller.importFile('/media/clip.mp4');
      final first = controller.addAdjustmentLayerClip();
      final second = controller.addAdjustmentLayerClip();
      expect(second.start, greaterThanOrEqualTo(first.end));
      expect(
        controller.timeline.tracks
            .where((t) => t.name == 'Adjustment')
            .single
            .clips,
        hasLength(2),
      );
    });
  });

  group('export planner + preview parity', () {
    test('layer composites in track order, preview lists it', () {
      final project = _project([
        _videoTrack(),
        core.Track(
          id: 'o',
          type: core.TrackType.overlay,
          name: 'Overlay',
          clips: [
            core.Clip(
              id: 'ov1',
              start: Duration.zero,
              duration: const Duration(seconds: 4),
              mediaId: 'ov',
              label: 'PiP',
            ),
          ],
        ),
        _adjustmentTrack(
          _layerClip(
            AdjustmentLayerSettings(opacity: 0.8, grade: _wheelGrade()),
          ),
        ),
      ]);
      final plan = planExport(
        project: project,
        bin: {
          'base': _asset('base', '/media/base.mp4'),
          'ov': _asset('ov', '/media/ov.mp4'),
        },
        preset: _preset(),
        tempOutputPath: '/tmp/wheels.mp4.part',
      );
      final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
      expect(graph, contains('colorbalance=rs=0.5'));
      expect(graph, contains("enable='between(t,1,3)'"));
      expect(plan.compositedClipIds, containsAll(['ov1', 'adj1']));
      // Adjustment fragment runs after the overlay composite:
      // it grades the tracks below it, overlay included.
      expect(
        graph.indexOf('blend=all_mode=normal:all_opacity=0.2'),
        greaterThan(graph.indexOf('overlay=')),
      );
      final layers = previewLayersAt(
        project,
        const Duration(milliseconds: 1500),
      );
      expect(
        layers.map((l) => l.kind),
        containsAllInOrder(['base', 'overlay', 'adjustment']),
      );
      expect(layers.last.detail, contains('opacity 80%'));
      // Outside the range the layer is not listed.
      expect(
        previewLayersAt(
          project,
          const Duration(milliseconds: 500),
        ).map((l) => l.kind),
        isNot(contains('adjustment')),
      );
      // Shader effects carry the layer for the CPU still.
      final fx = previewShaderEffectsAt(
        project,
        const Duration(milliseconds: 1500),
      );
      expect(fx.adjustmentLayers, hasLength(1));
      expect(fx.adjustmentLayers.single.opacity, 0.8);
      expect(fx.isIdentity, isFalse);
      final still = previewGraphStillPostFilters(
        project,
        const Duration(milliseconds: 1500),
      );
      expect(
        still.adjustmentFragments.join(';'),
        contains('blend=all_mode=normal'),
      );
    });

    test('disabled layer skipped, identity warns, unreadable refuses', () {
      final disabled = _project([
        _videoTrack(),
        _adjustmentTrack(
          _layerClip(
            AdjustmentLayerSettings(enabled: false, grade: _wheelGrade()),
          ),
        ),
      ]);
      final plan = planExport(
        project: disabled,
        bin: {'base': _asset('base', '/media/base.mp4')},
        preset: _preset(),
        tempOutputPath: '/tmp/wheels.mp4.part',
      );
      expect(plan.compositedClipIds, isNot(contains('adj1')));
      expect(plan.args.join(' '), isNot(contains('colorbalance=rs=0.5')));

      final identity = _project([
        _videoTrack(),
        _adjustmentTrack(
          _layerClip(AdjustmentLayerSettings(grade: ColourGradeNode())),
        ),
      ]);
      final identityPlan = planExport(
        project: identity,
        bin: {'base': _asset('base', '/media/base.mp4')},
        preset: _preset(),
        tempOutputPath: '/tmp/wheels.mp4.part',
      );
      expect(identityPlan.warnings.join(' '), contains('identity grade'));
      expect(identityPlan.compositedClipIds, isNot(contains('adj1')));

      final unreadable = _project([
        _videoTrack(),
        _adjustmentTrack(
          _baseClip(
            properties: {
              adjustmentLayerProperty: {'opacity': 'high'},
            },
          ).copyWith(id: 'adj1'),
        ),
      ]);
      expect(
        () => planExport(
          project: unreadable,
          bin: {'base': _asset('base', '/media/base.mp4')},
          preset: _preset(),
          tempOutputPath: '/tmp/wheels.mp4.part',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Adjustment layer'),
          ),
        ),
      );
      // Preview fails closed too: unreadable flag, no fake layer.
      final fx = previewShaderEffectsAt(
        unreadable,
        const Duration(milliseconds: 1500),
      );
      expect(fx.adjustmentUnreadable, isTrue);
      expect(fx.adjustmentLayers, isEmpty);
    });

    test('missing layer LUT refuses export', () {
      final project = _project([
        _videoTrack(),
        _adjustmentTrack(
          _layerClip(
            AdjustmentLayerSettings(
              grade: ColourGradeNode(
                lutPath: '/nonexistent/gone.cube',
                lutName: 'Gone',
              ),
            ),
          ),
        ),
      ]);
      expect(
        () => planExport(
          project: project,
          bin: {'base': _asset('base', '/media/base.mp4')},
          preset: _preset(),
          tempOutputPath: '/tmp/wheels.mp4.part',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('adjustment layer'),
          ),
        ),
      );
    });
  });

  group('Filters sheet Wheels + Layers tabs', () {
    Future<EditorController> pumpEditor(WidgetTester tester) async {
      final controller = EditorController(gateway: _FakeGateway());
      addTearDown(controller.dispose);
      await tester.runAsync(() => controller.importFile('/media/clip.mp4'));
      controller.selectClip(controller.videoTrack!.clips.single.id);
      // Tall phone: the test font inflates the sheet notes, so
      // 844px would push the wheel sliders below the fold.
      tester.view.physicalSize = const Size(390, 1100);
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

    testWidgets('wheel drag + luminance commit undoable grade', (tester) async {
      final controller = await pumpEditor(tester);
      await tester.tap(find.byKey(const Key('colour-tab-wheels')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wheel-lift')), findsOneWidget);
      expect(find.byKey(const Key('wheel-gamma')), findsOneWidget);
      expect(find.byKey(const Key('wheel-gain')), findsOneWidget);
      final lift = find.byKey(const Key('wheel-lift'));
      final gesture = await tester.startGesture(tester.getCenter(lift));
      await gesture.moveBy(const Offset(40, -10));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(controller.selectedColourGrade.wheels.lift.x, greaterThan(0.3));
      await tester.drag(
        find.byKey(const Key('wheel-gain-luminance')),
        const Offset(40, 0),
      );
      await tester.pumpAndSettle();
      expect(
        controller.selectedColourGrade.wheels.gain.luminance,
        greaterThan(0),
      );
      controller.undo();
      controller.undo();
      expect(controller.selectedColourGrade.wheels.isIdentity, isTrue);
    });

    testWidgets('add layer from Layers tab, opacity + disable', (tester) async {
      final controller = await pumpEditor(tester);
      await tester.tap(find.byKey(const Key('colour-tab-layers')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('layers-empty')), findsOneWidget);
      await tester.tap(find.byKey(const Key('layer-add')));
      await tester.pumpAndSettle();
      expect(controller.adjustmentClips, hasLength(1));
      expect(controller.selectedIsAdjustment, isTrue);
      expect(find.byKey(const Key('layer-opacity')), findsOneWidget);
      await tester.drag(
        find.byKey(const Key('layer-opacity')),
        const Offset(-60, 0),
      );
      await tester.pumpAndSettle();
      expect(controller.selectedAdjustmentLayer!.opacity, lessThan(1));
      await tester.tap(find.byKey(const Key('layer-enabled')));
      await tester.pumpAndSettle();
      expect(controller.selectedAdjustmentLayer!.enabled, isFalse);
      // Wheels tab now edits the layer grade.
      await tester.tap(find.byKey(const Key('colour-tab-wheels')));
      await tester.pumpAndSettle();
      final before = controller.selectedColourGrade.wheels.lift.x;
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('wheel-lift'))),
      );
      await gesture.moveBy(const Offset(-40, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(controller.selectedColourGrade.wheels.lift.x, lessThan(before));
    });
  });

  test(
    'real FFmpeg: wheels direction + layer range/opacity pixels',
    () async {
      final dir = Directory.systemTemp.createTempSync('wheels-layers');
      addTearDown(() => dir.deleteSync(recursive: true));
      final encoder = _h264Encoder()!;

      Future<String> makeClip(String name, String colourHex) async {
        final path = '${dir.path}/$name.mp4';
        final r = await Process.run('ffmpeg', [
          '-y',
          '-v',
          'error',
          '-f',
          'lavfi',
          '-i',
          'color=c=0x$colourHex:s=320x240:r=30:d=4',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=440:d=4',
          '-shortest',
          '-c:v',
          encoder,
          '-pix_fmt',
          'yuv420p',
          '-c:a',
          'aac',
          path,
        ]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
        return path;
      }

      Future<List<int>> pixelAt(
        String path,
        double seconds, {
        int x = 160,
        int y = 120,
      }) async {
        final frame = await Process.run('ffmpeg', [
          '-v',
          'error',
          '-ss',
          '$seconds',
          '-i',
          path,
          '-frames:v',
          '1',
          '-f',
          'rawvideo',
          '-pix_fmt',
          'rgb24',
          '-',
        ], stdoutEncoding: null);
        expect(frame.exitCode, 0, reason: '${frame.stderr}');
        final bytes = frame.stdout as List<int>;
        final i = (y * 320 + x) * 3;
        return bytes.sublist(i, i + 3);
      }

      // Dark warm base: lift-red wheels must push red up hard in
      // the shadows (measured colorbalance behaviour).
      final dark = await makeClip('dark', '402818');
      final wheelOut = '${dir.path}/wheel-out.mp4';
      var plan = planExport(
        project: _project([
          _videoTrack(
            _baseClip(
              properties: {colourGradeProperty: _wheelGrade().toJson()},
            ),
          ),
        ]),
        bin: {'base': _asset('base', dark)},
        preset: _preset(),
        tempOutputPath: wheelOut,
        videoEncoder: encoder,
      );
      var r = await Process.run('ffmpeg', plan.args);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final wheeled = await pixelAt(wheelOut, 0.5);
      // Source is ~(64,40,24); lift x=1 + gamma/gain shifts.
      expect(wheeled[0], greaterThan(85), reason: 'wheeled $wheeled');
      expect(wheeled[0], greaterThan(wheeled[1] + 30), reason: '$wheeled');

      // Adjustment layer 1..3s at opacity 0.5 with exposure +50
      // (x2): outside the range pixels stay at the source,
      // inside they sit halfway to double.
      final grey = await makeClip('grey', '404040');
      final layerOut = '${dir.path}/layer-out.mp4';
      plan = planExport(
        project: _project([
          _videoTrack(),
          _adjustmentTrack(
            _layerClip(
              AdjustmentLayerSettings(
                opacity: 0.5,
                grade: ColourGradeNode(
                  adjustment: colour.ColourAdjustment(exposure: 50),
                ),
              ),
            ),
          ),
        ]),
        bin: {'base': _asset('base', grey)},
        preset: _preset(),
        tempOutputPath: layerOut,
        videoEncoder: encoder,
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
        layerOut,
      ]);
      expect(probe.stdout.toString(), contains('320,240'));
      final before = await pixelAt(layerOut, 0.5);
      final inside = await pixelAt(layerOut, 2.0);
      final after = await pixelAt(layerOut, 3.5);
      expect(before[0], inInclusiveRange(54, 74), reason: 'before $before');
      expect(after[0], inInclusiveRange(54, 74), reason: 'after $after');
      // Halfway between 64 and 128 is 96 (codec tolerance).
      expect(inside[0], inInclusiveRange(84, 108), reason: 'inside $inside');

      // Overlay below the layer is graded too: bright overlay
      // patch over dark base, layer exposure inside its range.
      final overlaySrc = await makeClip('overlay', '606060');
      final overlayOut = '${dir.path}/overlay-out.mp4';
      plan = planExport(
        project: _project([
          _videoTrack(),
          core.Track(
            id: 'o',
            type: core.TrackType.overlay,
            name: 'Overlay',
            clips: [
              core.Clip(
                id: 'ov1',
                start: Duration.zero,
                duration: const Duration(seconds: 4),
                mediaId: 'ov',
                label: 'PiP',
              ),
            ],
          ),
          _adjustmentTrack(
            _layerClip(
              AdjustmentLayerSettings(
                grade: ColourGradeNode(
                  adjustment: colour.ColourAdjustment(exposure: 50),
                ),
              ),
            ),
          ),
        ]),
        bin: {'base': _asset('base', grey), 'ov': _asset('ov', overlaySrc)},
        preset: _preset(),
        tempOutputPath: overlayOut,
        videoEncoder: encoder,
      );
      r = await Process.run('ffmpeg', plan.args);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final ovBefore = await pixelAt(overlayOut, 0.5);
      final ovInside = await pixelAt(overlayOut, 2.0);
      expect(
        ovInside[0],
        greaterThan(ovBefore[0] + 40),
        reason: 'overlay before $ovBefore inside $ovInside',
      );
    },
    skip: _h264Encoder() != null ? false : 'no H.264 encoder / ffprobe on PATH',
  );
}
