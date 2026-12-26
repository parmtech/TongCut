import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/track_effects.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_track/tongcut_track.dart' as track;

/// N4d track/effects wiring: mask (linear/circle/rect, feather),
/// chroma key, blend modes, PiP add/placement, deshake
/// stabilization and minterpolate optical-flow slow motion —
/// Effects sheet -> undoable clip properties -> .tongcut
/// round-trip -> preview layer detail/outline -> export
/// filtergraph, with real-FFmpeg synthetic pixel checks.
/// Motion tracking has no engine and must stay labelled NOT RUN.
class _FakeGateway implements MediaGateway {
  @override
  String? get exportVideoEncoder => null;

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
      }),
      id: id,
      uri: uri,
      importedAt: DateTime.utc(2026),
    );

core.Project _project({
  Map<String, Object?> baseProps = const {},
  Map<String, Object?> overlayProps = const {},
  double baseSpeed = 1,
  int backgroundArgb = 0xFF000000,
}) {
  final now = DateTime.utc(2026);
  return core.Project(
    id: 'n4d',
    name: 'N4d track effects',
    canvas: core.CanvasSettings(
      width: 320,
      height: 240,
      backgroundColorArgb: backgroundArgb,
    ),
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
              speed: baseSpeed,
              properties: baseProps,
            ),
          ],
        ),
        core.Track(
          id: 'o',
          type: core.TrackType.overlay,
          name: 'Overlay',
          clips: [
            core.Clip(
              id: 'ov1',
              start: const Duration(seconds: 1),
              duration: const Duration(seconds: 2),
              mediaId: 'ov',
              label: 'Overlay',
              properties: overlayProps,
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
  id: 'n4d-test',
  label: '320x240',
  size: PlatformSize.landscape169,
  fps: 30,
  widthOverride: 320,
  heightOverride: 240,
);

String _graph(ExportPlan plan) =>
    plan.args[plan.args.indexOf('-filter_complex') + 1];

ExportPlan _plan(core.Project project) => planExport(
  project: project,
  bin: {
    'base': _asset('base', '/media/base.mp4'),
    'ov': _asset('ov', '/media/ov.mp4'),
  },
  preset: _preset(),
  tempOutputPath: '/tmp/n4d.mp4.part',
);

String? _h264Encoder() {
  try {
    final enc = Process.runSync('ffmpeg', ['-hide_banner', '-encoders']);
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

  group('storage: undoable + .tongcut round-trip', () {
    late EditorController controller;
    setUp(() {
      controller = EditorController(gateway: _FakeGateway());
    });
    tearDown(() => controller.dispose());

    test('setSelectedTrackEffects undo/redo + format round-trip', () async {
      await controller.importFile('/media/clip.mp4');
      final clip = controller.videoTrack!.clips.single;
      controller.selectClip(clip.id);
      final fx = ClipTrackEffects(
        mask: colour.CircleMask(radiusX: 0.35, radiusY: 0.35, feather: 0.08),
        chromaKey: defaultChromaKey(),
        stabilize: track.DeshakeSettings.strong,
        opticalFlow: true,
      );
      controller.setSelectedTrackEffects(fx);
      expect(controller.selectedTrackEffects, fx);

      final format = core.TongcutFormat();
      final restored = format.decodeString(
        format.encodeToString(controller.project),
      );
      expect(
        trackEffectsForClip(restored.timeline.clipById(clip.id)),
        fx,
        reason: 'mask/chroma/stabilize/optical round-trip .tongcut',
      );

      controller.undo();
      expect(controller.selectedTrackEffects.isIdentity, isTrue);
      controller.redo();
      expect(controller.selectedTrackEffects, fx);

      controller.setSelectedTrackEffects(const ClipTrackEffects());
      final cleared = controller.timeline.clipById(clip.id)!;
      for (final key in trackEffectProperties) {
        expect(cleared.properties.containsKey(key), isFalse, reason: key);
      }
    });

    test('addOverlayClipFromBin creates PiP overlay, undoable', () async {
      await controller.importFile('/media/clip.mp4');
      final mediaId = controller.mediaBin.single.id;
      final overlay = controller.addOverlayClipFromBin(mediaId);
      expect(overlay, isNotNull);
      expect(controller.clipsOfType(core.TrackType.overlay), hasLength(1));
      expect(controller.selectedClipId, overlay!.id);
      final fx = controller.selectedTrackEffects;
      expect(fx.pip, isNotNull);
      expect(fx.pip!.widthFraction, 0.35);
      controller.undo();
      expect(controller.clipsOfType(core.TrackType.overlay), isEmpty);
      controller.redo();
      expect(controller.clipsOfType(core.TrackType.overlay), hasLength(1));
    });

    test('unreadable effect data throws, identity fallback in editor', () {
      final clip = core.Clip(
        id: 'x',
        start: Duration.zero,
        duration: const Duration(seconds: 1),
        label: 'X',
        properties: const {
          'mask': {'type': 'sparkle'},
        },
      );
      expect(() => trackEffectsForClip(clip), throwsFormatException);
      expect(trackEffectsForClipOrIdentity(clip).isIdentity, isTrue);
    });
  });

  group('export planner filtergraph', () {
    test('overlay mask+chroma+PiP+stabilize+optical compile', () {
      final fx = ClipTrackEffects(
        mask: colour.RectMask(width: 0.8, height: 0.6, feather: 0.05),
        chromaKey: defaultChromaKey(),
        pip: colour.PipTransform.inCorner(
          colour.PipCorner.bottomRight,
          widthFraction: 0.5,
          cornerRadiusFraction: 0.1,
        ),
        stabilize: const track.DeshakeSettings(),
      );
      final plan = _plan(_project(overlayProps: fx.toProperties()));
      final graph = _graph(plan);
      expect(graph, contains('chromakey=color=0x00ff00'));
      expect(graph, contains('despill=type=green'));
      expect(graph, contains('geq='));
      expect(graph, contains('deshake=rx=16'));
      // PiP: half canvas width, bottom-right placement.
      expect(graph, contains('scale=160:'));
      expect(graph, contains('overlay=x=150:y='));
      expect(plan.compositedClipIds, ['ov1']);
    });

    test('linear + circle masks compile geq alpha', () {
      for (final mask in [
        colour.LinearMask(angleDegrees: 30, feather: 0.2),
        colour.CircleMask(feather: 0.1, invert: true),
      ]) {
        final plan = _plan(
          _project(overlayProps: ClipTrackEffects(mask: mask).toProperties()),
        );
        expect(_graph(plan), contains("geq=r='r(X,Y)'"));
      }
    });

    test('blend mode pads, blends, crops box back over base', () {
      final fx = ClipTrackEffects(
        blendMode: colour.BlendMode.multiply,
        blendOpacity: 0.8,
        pip: colour.PipTransform.inCorner(
          colour.PipCorner.topLeft,
          widthFraction: 0.5,
        ),
      );
      final graph = _graph(_plan(_project(overlayProps: fx.toProperties())));
      expect(graph, contains('pad=320:240:'));
      expect(graph, contains('blend=c0_mode=multiply'));
      expect(graph, contains('all_opacity=0.8'));
      expect(graph, contains('tpad=start_mode=add'));
      expect(graph, contains('crop=160:'));
    });

    test('base mask/chroma reveal canvas bg; stabilize+optical', () {
      final fx = ClipTrackEffects(
        mask: colour.CircleMask(radiusX: 0.4, radiusY: 0.4),
        stabilize: track.DeshakeSettings.light,
        opticalFlow: true,
      );
      final plan = _plan(
        _project(baseProps: fx.toProperties(), baseSpeed: 0.5),
      );
      final graph = _graph(plan);
      expect(graph, contains('deshake=rx=16'));
      expect(graph, contains('minterpolate=fps=30'));
      expect(graph, contains('color=c=0x000000:s=320x240'));
      expect(graph, contains('[vbg0][vfg0]overlay=0:0'));
    });

    test('honest refusals and warnings, nothing silently dropped', () {
      // HSL blend mode: no FFmpeg equivalent.
      expect(
        () => _plan(
          _project(
            overlayProps: const ClipTrackEffects(
              blendMode: colour.BlendMode.hue,
            ).toProperties(),
          ),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('blend'),
          ),
        ),
      );
      // Blend + chroma cannot combine (blend ignores alpha).
      expect(
        () => _plan(
          _project(
            overlayProps: ClipTrackEffects(
              blendMode: colour.BlendMode.screen,
              chromaKey: defaultChromaKey(),
            ).toProperties(),
          ),
        ),
        throwsStateError,
      );
      // Unreadable mask refuses.
      expect(
        () => _plan(
          _project(
            overlayProps: const {
              'mask': {'type': 'sparkle'},
            },
          ),
        ),
        throwsStateError,
      );
      // Blend/PiP on base warns; optical at 1x warns.
      final plan = _plan(
        _project(
          baseProps: ClipTrackEffects(
            blendMode: colour.BlendMode.screen,
            pip: colour.PipTransform.inCorner(colour.PipCorner.topLeft),
            opticalFlow: true,
          ).toProperties(),
        ),
      );
      expect(plan.warnings.join(' '), contains('Blend/PiP on base clip'));
      expect(plan.warnings.join(' '), contains('Optical-flow'));
    });

    test('preview layers carry effect detail in paint order', () {
      final project = _project(
        baseProps: const ClipTrackEffects(stabilize: track.DeshakeSettings())
            .toProperties(),
        overlayProps: ClipTrackEffects(
          mask: colour.CircleMask(),
          chromaKey: defaultChromaKey(),
          pip: colour.PipTransform.inCorner(colour.PipCorner.bottomRight),
        ).toProperties(),
      );
      final layers = previewLayersAt(project, const Duration(seconds: 2));
      expect(layers.map((l) => l.kind), ['base', 'overlay']);
      expect(layers[0].detail, 'stabilize');
      expect(layers[1].detail, 'chroma+mask-circle+pip');
    });
  });

  group('Effects sheet (widget)', () {
    late EditorController controller;
    setUp(() {
      controller = EditorController(gateway: _FakeGateway());
    });
    tearDown(() => controller.dispose());

    testWidgets('PiP add, mask/chroma/blend/stabilize, tracking NOT RUN', (
      tester,
    ) async {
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
      await tester.runAsync(() => controller.importFile('/media/clip.mp4'));
      await tester.pumpAndSettle();
      final mediaId = controller.mediaBin.single.id;

      final tile = find.descendant(
        of: find.byKey(const Key('side-inspector')),
        matching: find.text('Effects'),
      );
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('effects-sheet')), findsOneWidget);

      // Add the imported clip as a PiP overlay from the sheet.
      await tester.ensureVisible(find.byKey(Key('pip-add-$mediaId')));
      await tester.tap(find.byKey(Key('pip-add-$mediaId')));
      await tester.pumpAndSettle();
      expect(controller.clipsOfType(core.TrackType.overlay), hasLength(1));
      expect(controller.selectedTrackEffects.pip, isNotNull);

      // Mask circle + chroma + blend screen + stabilize strong.
      await tester.ensureVisible(find.byKey(const Key('fx-mask-circle')));
      await tester.tap(find.byKey(const Key('fx-mask-circle')));
      await tester.pumpAndSettle();
      expect(controller.selectedTrackEffects.mask, isA<colour.CircleMask>());

      await tester.ensureVisible(find.byKey(const Key('fx-blend-screen')));
      await tester.tap(find.byKey(const Key('fx-blend-screen')));
      await tester.pumpAndSettle();
      expect(
        controller.selectedTrackEffects.blendMode,
        colour.BlendMode.screen,
      );

      await tester.ensureVisible(find.byKey(const Key('fx-stabilize-strong')));
      await tester.tap(find.byKey(const Key('fx-stabilize-strong')));
      await tester.pumpAndSettle();
      expect(
        controller.selectedTrackEffects.stabilize,
        track.DeshakeSettings.strong,
      );

      await tester.ensureVisible(find.byKey(const Key('fx-tracking-not-run')));
      expect(find.byKey(const Key('fx-tracking-not-run')), findsOneWidget);
      expect(find.textContaining('NOT RUN'), findsWidgets);

      // Close sheet: preview outline + layer detail show effects.
      await tester.tap(find.byIcon(Icons.close).last);
      await tester.pumpAndSettle();
      controller.setPlayhead(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      final overlay = controller.clipsOfType(core.TrackType.overlay).single;
      expect(find.byKey(Key('preview-fx-${overlay.id}')), findsOneWidget);
      expect(
        controller.previewLayers.map((l) => l.detail).join(' '),
        contains('mask-circle'),
      );
    });
  });

  group('real FFmpeg synthetic export (pixels)', () {
    Future<Directory> genMedia(Map<String, List<String>> sources) async {
      final dir = await Directory.systemTemp.createTemp('tongcut-n4d');
      addTearDown(() => dir.delete(recursive: true));
      for (final entry in sources.entries) {
        final r = await Process.run('ffmpeg', [
          '-y',
          '-v',
          'error',
          ...entry.value,
          '-c:v',
          _h264Encoder()!,
          '-pix_fmt',
          'yuv420p',
          '-c:a',
          'aac',
          '-shortest',
          '${dir.path}/${entry.key}.mp4',
        ]);
        expect(r.exitCode, 0, reason: '${entry.key}: ${r.stderr}');
      }
      return dir;
    }

    Future<Map<String, media.ProbedMediaAsset>> probeBin(
      Directory dir,
      List<String> ids,
    ) async {
      final gateway = ProcessMediaGateway();
      return {
        for (final id in ids)
          id: media.FfprobeParser.parseAsset(
            await gateway.probeJson('${dir.path}/$id.mp4'),
            id: id,
            uri: '${dir.path}/$id.mp4',
            importedAt: DateTime.utc(2026),
          ),
      };
    }

    Future<List<int>> pixelAt(String path, String ss, int x, int y) async {
      final r = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-ss',
        ss,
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
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final bytes = r.stdout as List<int>;
      final i = (y * 320 + x) * 3;
      return [bytes[i], bytes[i + 1], bytes[i + 2]];
    }

    test('chroma+mask+PiP: keyed green reveals base, subject stays', () async {
      final dir = await genMedia({
        'base': [
          '-f',
          'lavfi',
          '-i',
          'color=c=red:s=320x240:r=30:d=4',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=440:sample_rate=48000:d=4',
        ],
        // Green screen with a blue subject box in the centre.
        'ov': [
          '-f',
          'lavfi',
          '-i',
          'color=c=0x00FF00:s=320x240:r=30:d=4,'
              'drawbox=x=110:y=70:w=100:h=100:color=blue:t=fill',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=880:sample_rate=48000:d=4',
        ],
      });
      final fx = ClipTrackEffects(
        mask: colour.CircleMask(radiusX: 0.45, radiusY: 0.45, feather: 0.02),
        chromaKey: colour.ChromaKey(
          keyColor: const colour.RgbColor(0, 255, 0),
          similarity: 0.2,
          blend: 0.05,
          spill: 0.5,
        ),
        pip: colour.PipTransform.inCorner(
          colour.PipCorner.bottomRight,
          widthFraction: 0.5,
          heightFraction: 0.5,
        ),
      );
      final out = '${dir.path}/out.mp4';
      final plan = planExport(
        project: _project(overlayProps: fx.toProperties()),
        bin: await probeBin(dir, ['base', 'ov']),
        preset: _preset(),
        tempOutputPath: out,
        videoEncoder: _h264Encoder(),
      );
      final run = await Process.run('ffmpeg', plan.args);
      expect(run.exitCode, 0, reason: '${run.stderr}');
      // PiP box: x 150..310, y ~110..230 (160 wide, 120 high).
      // Centre of PiP = blue subject.
      final centre = await pixelAt(out, '2', 230, 170);
      expect(centre[2], greaterThan(150), reason: 'centre $centre');
      expect(centre[0], lessThan(90), reason: 'centre $centre');
      // PiP corner: green keyed out + outside circle mask = red.
      final corner = await pixelAt(out, '2', 158, 118);
      expect(corner[0], greaterThan(170), reason: 'corner $corner');
      expect(corner[1], lessThan(90), reason: 'corner $corner');
      // Outside PiP, before overlay starts: plain red base.
      final early = await pixelAt(out, '0.5', 230, 170);
      expect(early[0], greaterThan(170), reason: 'early $early');
    }, skip: _h264Encoder() == null ? 'no H.264 encoder on this host' : false);

    test('blend multiply only inside PiP box; base mask reveals bg', () async {
      final dir = await genMedia({
        'base': [
          '-f',
          'lavfi',
          '-i',
          'color=c=red:s=320x240:r=30:d=4',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=440:sample_rate=48000:d=4',
        ],
        'ov': [
          '-f',
          'lavfi',
          '-i',
          'color=c=blue:s=320x240:r=30:d=4',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=880:sample_rate=48000:d=4',
        ],
      });
      final bin = await probeBin(dir, ['base', 'ov']);
      final fx = ClipTrackEffects(
        blendMode: colour.BlendMode.multiply,
        pip: colour.PipTransform.inCorner(
          colour.PipCorner.topLeft,
          widthFraction: 0.5,
        ),
      );
      final out = '${dir.path}/blend.mp4';
      final plan = planExport(
        project: _project(overlayProps: fx.toProperties()),
        bin: bin,
        preset: _preset(),
        tempOutputPath: out,
        videoEncoder: _h264Encoder(),
      );
      final run = await Process.run('ffmpeg', plan.args);
      expect(run.exitCode, 0, reason: '${run.stderr}');
      // Inside box (multiply red*blue ~ black), outside red.
      final inside = await pixelAt(out, '2', 80, 60);
      expect(inside[0], lessThan(60), reason: 'inside $inside');
      expect(inside[2], lessThan(60), reason: 'inside $inside');
      final outside = await pixelAt(out, '2', 280, 200);
      expect(outside[0], greaterThan(170), reason: 'outside $outside');
      // Before the overlay range the box area is plain red.
      final early = await pixelAt(out, '0.5', 80, 60);
      expect(early[0], greaterThan(170), reason: 'early $early');

      // Base circle mask over red canvas background.
      final masked = '${dir.path}/masked.mp4';
      final maskPlan = planExport(
        project: _project(
          baseProps: ClipTrackEffects(
            mask: colour.CircleMask(radiusX: 0.3, radiusY: 0.3, feather: 0.01),
          ).toProperties(),
          backgroundArgb: 0xFFFF0000,
        ),
        // Blue clip as the base so mask vs background differ.
        bin: {'base': bin['ov']!, 'ov': bin['ov']!},
        preset: _preset(),
        tempOutputPath: masked,
        videoEncoder: _h264Encoder(),
      );
      final maskRun = await Process.run('ffmpeg', maskPlan.args);
      expect(maskRun.exitCode, 0, reason: '${maskRun.stderr}');
      final centre = await pixelAt(masked, '0.5', 160, 120);
      expect(centre[2], greaterThan(150), reason: 'base centre $centre');
      expect(centre[0], lessThan(90), reason: 'base centre $centre');
      final corner = await pixelAt(masked, '0.5', 8, 8);
      expect(corner[0], greaterThan(170), reason: 'bg corner $corner');
      expect(corner[2], lessThan(90), reason: 'bg corner $corner');
    }, skip: _h264Encoder() == null ? 'no H.264 encoder on this host' : false);

    test('stabilize (deshake) + optical-flow slow-mo export runs', () async {
      final dir = await genMedia({
        'base': [
          '-f',
          'lavfi',
          '-i',
          'testsrc2=s=320x240:r=30:d=2',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=440:sample_rate=48000:d=2',
        ],
        'ov': [
          '-f',
          'lavfi',
          '-i',
          'color=c=blue:s=320x240:r=30:d=4',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=880:sample_rate=48000:d=4',
        ],
      });
      final fx = ClipTrackEffects(
        stabilize: track.DeshakeSettings.light,
        opticalFlow: true,
      );
      final out = '${dir.path}/stab.mp4';
      final plan = planExport(
        project: _project(baseProps: fx.toProperties(), baseSpeed: 0.5),
        bin: await probeBin(dir, ['base', 'ov']),
        preset: _preset(),
        tempOutputPath: out,
        videoEncoder: _h264Encoder(),
      );
      expect(_graph(plan), contains('deshake='));
      expect(_graph(plan), contains('minterpolate='));
      final run = await Process.run('ffmpeg', plan.args);
      expect(run.exitCode, 0, reason: '${run.stderr}');
      expect(File(out).lengthSync(), greaterThan(10000));
    }, skip: _h264Encoder() == null ? 'no H.264 encoder on this host' : false);
  });
}
