import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/colour_grade.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/template_slot_sheet.dart';
import 'package:tongcut/editor/template_slots.dart';
import 'package:tongcut/home/draft_store.dart';
import 'package:tongcut/home/template_catalog.dart';
import 'package:tongcut/home/user_template.dart';
import 'package:tongcut/photo/photo_exporter.dart';
import 'package:tongcut/screens/photo_screen.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_beauty/tongcut_beauty.dart' as beauty;
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_motion/tongcut_motion.dart' as motion;
import 'package:tongcut_render/tongcut_render.dart';

/// Slice 7: template media-slot flow (fill/replace/trim/clear,
/// undoable, empty slots refuse export by name, template grade +
/// transition apply on first fill), multi-photo collage export,
/// and photo background blur (preview = export composition).
/// Real-FFmpeg pixel proof for filled slots; device NOT RUN.
class FakeGateway extends MediaGateway {
  @override
  String? get exportVideoEncoder => null;

  static String probeJsonFor(String path) {
    final audioOnly = path.endsWith('.mp3');
    final dur = path.contains('short') ? '1.000000' : '6.000000';
    return jsonEncode({
      'streams': [
        if (!audioOnly)
          {
            'index': 0,
            'codec_name': 'h264',
            'codec_type': 'video',
            'width': 320,
            'height': 240,
            'pix_fmt': 'yuv420p',
            'r_frame_rate': '30/1',
            'avg_frame_rate': '30/1',
            'duration': dur,
            'disposition': {'attached_pic': 0},
          },
        {
          'index': audioOnly ? 0 : 1,
          'codec_name': audioOnly ? 'mp3' : 'aac',
          'codec_type': 'audio',
          'sample_rate': '48000',
          'channels': 2,
          'duration': dur,
          'disposition': {'attached_pic': 0},
        },
      ],
      'format': {
        'format_name': audioOnly ? 'mp3' : 'mov,mp4',
        'duration': dur,
        'size': '123456',
      },
    });
  }

  @override
  Future<String> probeJson(String path) async => probeJsonFor(path);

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

core.Project _templateProject() {
  final now = DateTime.utc(2026);
  core.Clip slot(int i) => core.Clip(
    id: 'slot-$i',
    start: Duration(seconds: i * 2),
    duration: const Duration(seconds: 2),
    label: 'Slot ${i + 1} — add media',
    properties: {
      'templateId': 'test-template',
      'templateSlot': i,
      'templatePlaceholder': true,
      'transitionIn': 'fade-soft',
      'filterId': 'warm',
    },
  );
  return core.Project(
    id: 'template-slots-test',
    name: 'Template slots (synthetic)',
    canvas: core.CanvasSettings(width: 320, height: 240),
    fps: 30,
    timeline: core.Timeline(
      tracks: [
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          name: 'Video',
          clips: [slot(0), slot(1), slot(2)],
        ),
        core.Track(
          id: 't',
          type: core.TrackType.text,
          name: 'Text',
          clips: [
            core.Clip(
              id: 'tx',
              start: const Duration(seconds: 4),
              duration: const Duration(seconds: 2),
              label: 'end card',
              text: 'end card',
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
  id: 'template-slots-test',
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

Future<File> _writePng(
  Directory dir,
  String name, {
  required int width,
  required int height,
  required void Function(ui.Canvas canvas) draw,
}) async {
  final recorder = ui.PictureRecorder();
  draw(ui.Canvas(recorder));
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(data!.buffer.asUint8List(), flush: true);
  return file;
}

Future<({Uint8List rgba, int width, int height})> _decode(File file) async {
  final codec = await ui.instantiateImageCodec(await file.readAsBytes());
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final result = (
    rgba: data!.buffer.asUint8List(),
    width: frame.image.width,
    height: frame.image.height,
  );
  frame.image.dispose();
  codec.dispose();
  return result;
}

({int r, int g, int b}) _pixel(
  ({Uint8List rgba, int width, int height}) img,
  int x,
  int y,
) {
  final i = (y * img.width + x) * 4;
  return (r: img.rgba[i], g: img.rgba[i + 1], b: img.rgba[i + 2]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('template slot controller', () {
    test(
      'fill applies grade+transition, replace keeps grade, clear/undo',
      () async {
        final c = EditorController(
          gateway: FakeGateway(),
          project: _templateProject(),
        );
        addTearDown(c.dispose);
        expect(c.templateSlots, hasLength(3));
        expect(c.filledTemplateSlotCount, 0);

        final grade = ColourGradeNode(
          adjustment: colour.ColourAdjustment(saturation: -50),
        );
        final fade = motion.TransitionInstance(
          kind: motion.TransitionKind.dissolve,
          durationSeconds: 0.5,
          presetId: 'pack-fade-soft',
          xfadeOverride: 'fade',
        );
        expect(
          await c.importIntoTemplateSlot(
            'slot-0',
            '/media/red.mp4',
            templateGrade: grade,
            packFilterId: 'warm',
            transitionOut: fade,
          ),
          isTrue,
        );
        var clip = c.timeline.clipById('slot-0')!;
        expect(clip.mediaId, isNotNull);
        expect(clip.properties['templatePlaceholder'], isFalse);
        expect(clip.properties['templateSlot'], 0);
        expect(clip.properties['packFilterId'], 'warm');
        expect(colourGradeForClip(clip).isIdentity, isFalse);
        expect(c.filledTemplateSlotCount, 1);
        // Transition to the next slot recorded for real.
        expect(c.timeline.transitionAfter('slot-0'), isNotNull);
        expect(c.status, contains('1 of 3 slots filled'));

        // Replace: media swaps, user/template grade not overwritten
        // by a second template grade, no duplicate transition.
        final firstMedia = clip.mediaId;
        expect(
          await c.importIntoTemplateSlot(
            'slot-0',
            '/media/blue.mp4',
            templateGrade: ColourGradeNode(
              adjustment: colour.ColourAdjustment(saturation: 80),
            ),
            packFilterId: 'cool',
            transitionOut: fade,
          ),
          isTrue,
        );
        clip = c.timeline.clipById('slot-0')!;
        expect(clip.mediaId, isNot(firstMedia));
        expect(clip.properties['packFilterId'], 'warm');
        expect(
          c.timeline.transitions.where((t) => t.fromClipId == 'slot-0'),
          hasLength(1),
        );

        // Clear back to placeholder, then undo restores the fill.
        expect(c.clearTemplateSlot('slot-0'), isTrue);
        clip = c.timeline.clipById('slot-0')!;
        expect(clip.mediaId, isNull);
        expect(clip.properties['templatePlaceholder'], isTrue);
        expect(c.clearTemplateSlot('slot-0'), isFalse);
        c.undo();
        expect(c.timeline.clipById('slot-0')!.mediaId, isNotNull);
        c.redo();
        expect(c.timeline.clipById('slot-0')!.mediaId, isNull);
      },
    );

    test('refusals: audio, too short, non-slot, missing bin', () async {
      final c = EditorController(
        gateway: FakeGateway(),
        project: _templateProject(),
      );
      addTearDown(c.dispose);
      expect(
        await c.importIntoTemplateSlot('slot-1', '/media/song.mp3'),
        isFalse,
      );
      expect(c.status, contains('audio-only'));
      expect(c.timeline.clipById('slot-1')!.mediaId, isNull);

      expect(
        await c.importIntoTemplateSlot('slot-1', '/media/short.mp4'),
        isFalse,
      );
      expect(c.status, contains('Shorten the slot'));
      expect(c.timeline.clipById('slot-1')!.mediaId, isNull);

      expect(c.fillTemplateSlot('tx', 'whatever'), isFalse);
      expect(c.status, contains('not a template media slot'));
      expect(c.fillTemplateSlot('slot-1', 'ghost'), isFalse);
      expect(c.status, contains('not in the bin'));
      expect(
        c.trimTemplateSlot('tx', duration: const Duration(seconds: 1)),
        isFalse,
      );
    });

    test('trim source-in + ripple length keeps later clips in sync', () async {
      final c = EditorController(
        gateway: FakeGateway(),
        project: _templateProject(),
      );
      addTearDown(c.dispose);
      expect(
        await c.importIntoTemplateSlot('slot-0', '/media/red.mp4'),
        isTrue,
      );
      // Source window 3s..5s of the 6s source.
      expect(
        c.trimTemplateSlot('slot-0', sourceIn: const Duration(seconds: 3)),
        isTrue,
      );
      expect(
        c.timeline.clipById('slot-0')!.sourceIn,
        const Duration(seconds: 3),
      );
      // Past the source end: refused.
      expect(
        c.trimTemplateSlot('slot-0', sourceIn: const Duration(seconds: 5)),
        isFalse,
      );
      // Lengthen slot 0 by 1s: slots 1/2 and the text clip ripple.
      expect(
        c.trimTemplateSlot(
          'slot-0',
          duration: const Duration(seconds: 3),
          sourceIn: Duration.zero,
        ),
        isTrue,
      );
      expect(
        c.timeline.clipById('slot-0')!.duration,
        const Duration(seconds: 3),
      );
      expect(c.timeline.clipById('slot-1')!.start, const Duration(seconds: 3));
      expect(c.timeline.clipById('slot-2')!.start, const Duration(seconds: 5));
      expect(c.timeline.clipById('tx')!.start, const Duration(seconds: 5));
      c.undo();
      expect(c.timeline.clipById('slot-1')!.start, const Duration(seconds: 2));
    });

    test('empty slots refuse export by name; filled plan compiles', () async {
      final c = EditorController(
        gateway: FakeGateway(),
        project: _templateProject(),
      );
      addTearDown(c.dispose);
      expect(
        () => planExport(
          project: c.project,
          bin: c.binById,
          preset: _preset(),
          tempOutputPath: '/tmp/out.mp4',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Slot 1, Slot 2, Slot 3'),
          ),
        ),
      );
      for (var i = 0; i < 3; i++) {
        expect(
          await c.importIntoTemplateSlot('slot-$i', '/media/clip$i.mp4'),
          isTrue,
        );
      }
      final plan = planExport(
        project: c.project,
        bin: c.binById,
        preset: _preset(),
        tempOutputPath: '/tmp/out.mp4',
      );
      expect(plan.args.join(' '), contains('/media/clip0.mp4'));
      expect(plan.args.join(' '), contains('/media/clip2.mp4'));
    });

    test('starter + user templates instantiate addressable slots', () {
      final template = assets.TemplateDef(
        id: 't1',
        name: 'T1',
        category: 'test',
        canvas: '9:16',
        filterId: 'warm',
        textStyleId: '',
        slots: const [
          assets.TemplateSlot(index: 0, durationSeconds: 2, transitionIn: 'fade-soft'),
          assets.TemplateSlot(index: 1, durationSeconds: 3, transitionIn: 'fade-soft'),
        ],
        textSlots: const [],
      );
      final project = projectFromTemplate(
        template,
        id: 'p1',
        now: DateTime.utc(2026),
      );
      final slots = templateSlotClips(project.timeline);
      expect(slots.map(templateSlotName), ['Slot 1', 'Slot 2']);
      expect(slots.every(isEmptyTemplateSlot), isTrue);

      // Save-own template placeholders are numbered too.
      final filled = _templateProject();
      final user = userTemplateFromProject(
        filled,
        id: 'u1',
        name: 'Mine',
        now: DateTime.utc(2026),
      );
      expect(user.placeholderCount, 3); // empty slots stay placeholders
      final withMedia = filled.copyWith(
        timeline: core.Timeline(
          tracks: [
            core.Track(
              id: 'v',
              type: core.TrackType.video,
              name: 'Video',
              clips: [
                core.Clip(
                  id: 'a',
                  start: Duration.zero,
                  duration: const Duration(seconds: 2),
                  mediaId: 'm1',
                  label: 'A',
                ),
                core.Clip(
                  id: 'b',
                  start: const Duration(seconds: 2),
                  duration: const Duration(seconds: 2),
                  mediaId: 'm2',
                  label: 'B',
                ),
              ],
            ),
          ],
        ),
        mediaAssets: [
          core.MediaAsset(
            id: 'm1',
            uri: '/private/a.mp4',
            kind: core.MediaKind.video,
            displayName: 'a.mp4',
          ),
          core.MediaAsset(
            id: 'm2',
            uri: '/private/b.mp4',
            kind: core.MediaKind.video,
            displayName: 'b.mp4',
          ),
        ],
      );
      final user2 = userTemplateFromProject(
        withMedia,
        id: 'u2',
        name: 'Mine 2',
        now: DateTime.utc(2026),
      );
      final userSlots = templateSlotClips(user2.snapshot.timeline);
      expect(userSlots.map(templateSlotName), ['Slot 1', 'Slot 2']);
      expect(userSlots.every(isEmptyTemplateSlot), isTrue);
    });
  });

  testWidgets('slot sheet shows fill state and clears a slot', (tester) async {
    final c = EditorController(
      gateway: FakeGateway(),
      project: _templateProject(),
    );
    addTearDown(c.dispose);
    await c.importIntoTemplateSlot('slot-0', '/media/red.mp4');
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              key: const Key('open-slots'),
              onPressed: () => showTemplateSlotSheet(context, c),
              child: const Text('Slots'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-slots')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('template-slot-sheet')), findsOneWidget);
    expect(find.textContaining('1 of 3 slots filled'), findsOneWidget);
    expect(find.byKey(const Key('template-slot-clear-slot-0')), findsOneWidget);
    await tester.tap(find.byKey(const Key('template-slot-clear-slot-0')));
    await tester.pumpAndSettle();
    expect(c.timeline.clipById('slot-0')!.mediaId, isNull);
    expect(find.textContaining('0 of 3 slots filled'), findsOneWidget);
  });

  group('photo collage + background blur', () {
    test('session JSON round-trips; old JSON still loads', () {
      final session = beauty.PhotoEditSession(
        imageRef: '/a.png',
        imageWidth: 200,
        imageHeight: 100,
        collageImageRefs: const ['/b.png', '/c.png'],
        collageStyle: beauty.CollageStyle.heroLeft,
        backgroundBlurSigma: 18,
      );
      final restored = beauty.PhotoEditSession.fromJson(session.toJson());
      expect(restored.collageImageRefs, ['/b.png', '/c.png']);
      expect(restored.collageStyle, beauty.CollageStyle.heroLeft);
      expect(restored.backgroundBlurSigma, 18);
      expect(restored.collageCount, 3);

      final old = beauty.PhotoEditSession.fromJson({
        'imageRef': '/a.png',
        'imageWidth': 200,
        'imageHeight': 100,
      });
      expect(old.collageCount, 1);
      expect(old.backgroundBlurSigma, 0);

      // Blur canvas: aspect is the canvas, photo uncropped inside.
      final blurred = beauty.PhotoEditSession(
        imageRef: '/a.png',
        imageWidth: 200,
        imageHeight: 100,
        backgroundBlurSigma: 20,
      ).withAspect(beauty.PhotoAspect.square);
      expect(blurred.crop, beauty.NormRect.full);
      expect(blurred.outputPixelSize, (width: 200, height: 200));

      expect(
        () => beauty.PhotoEditSession(
          imageRef: '/a.png',
          imageWidth: 10,
          imageHeight: 10,
          collageImageRefs: List.filled(9, '/x.png'),
        ),
        throwsArgumentError,
      );
      expect(
        () => beauty.PhotoEditSession(
          imageRef: '/a.png',
          imageWidth: 10,
          imageHeight: 10,
          backgroundBlurSigma: 99,
        ),
        throwsArgumentError,
      );
    });

    test(
      'collage export renders real cells; missing photo fails closed',
      () async {
        final dir = await Directory.systemTemp.createTemp('tongcut-collage');
        addTearDown(() => dir.delete(recursive: true));
        final red = await _writePng(
          dir,
          'red.png',
          width: 100,
          height: 100,
          draw: (canvas) => canvas.drawRect(
            const ui.Rect.fromLTWH(0, 0, 100, 100),
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          ),
        );
        final blue = await _writePng(
          dir,
          'blue.png',
          width: 100,
          height: 100,
          draw: (canvas) => canvas.drawRect(
            const ui.Rect.fromLTWH(0, 0, 100, 100),
            ui.Paint()..color = const ui.Color(0xFF0000FF),
          ),
        );
        const exporter = PhotoExporter();
        final result = await exporter.export(
          session: beauty.PhotoEditSession(
            imageRef: red.path,
            imageWidth: 100,
            imageHeight: 100,
            collageImageRefs: [blue.path],
          ),
          outputDir: Directory('${dir.path}/out'),
        );
        final img = await _decode(result.file);
        expect(img.width, 100);
        // Grid of 2 = two columns: left cell red, right cell blue,
        // carbon gap between.
        final left = _pixel(img, 20, 50);
        final right = _pixel(img, 80, 50);
        final gap = _pixel(img, 50, 50);
        expect(left.r, greaterThan(200));
        expect(left.b, lessThan(60));
        expect(right.b, greaterThan(200));
        expect(right.r, lessThan(60));
        expect(gap.r, lessThan(40));
        expect(gap.b, lessThan(40));

        await expectLater(
          exporter.export(
            session: beauty.PhotoEditSession(
              imageRef: red.path,
              imageWidth: 100,
              imageHeight: 100,
              collageImageRefs: ['${dir.path}/missing.png'],
            ),
            outputDir: Directory('${dir.path}/out2'),
          ),
          throwsA(
            isA<PhotoExportException>().having(
              (e) => e.message,
              'message',
              contains('missing.png'),
            ),
          ),
        );
      },
    );

    test('background blur export: sharp centre, blurred margins', () async {
      final dir = await Directory.systemTemp.createTemp('tongcut-blur');
      addTearDown(() => dir.delete(recursive: true));
      // Wide photo: left half red, right half blue.
      final wide = await _writePng(
        dir,
        'wide.png',
        width: 200,
        height: 100,
        draw: (canvas) {
          canvas.drawRect(
            const ui.Rect.fromLTWH(0, 0, 100, 100),
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          );
          canvas.drawRect(
            const ui.Rect.fromLTWH(100, 0, 100, 100),
            ui.Paint()..color = const ui.Color(0xFF0000FF),
          );
        },
      );
      final session = beauty.PhotoEditSession(
        imageRef: wide.path,
        imageWidth: 200,
        imageHeight: 100,
        backgroundBlurSigma: 20,
      ).withAspect(beauty.PhotoAspect.square);
      final result = await const PhotoExporter().export(
        session: session,
        outputDir: Directory('${dir.path}/out'),
      );
      expect(result.width, 200);
      expect(result.height, 200);
      final img = await _decode(result.file);
      // Sharp fitted photo occupies the middle band (y 50..150).
      final centreLeft = _pixel(img, 40, 100);
      final centreRight = _pixel(img, 160, 100);
      expect(centreLeft.r, greaterThan(200));
      expect(centreLeft.b, lessThan(60));
      expect(centreRight.b, greaterThan(200));
      expect(centreRight.r, lessThan(60));
      // Top margin is the blurred cover-fill: red and blue mix
      // near the centre seam instead of a sharp edge or black.
      final margin = _pixel(img, 100, 12);
      expect(margin.r, greaterThan(40), reason: 'blurred margin $margin');
      expect(margin.b, greaterThan(40), reason: 'blurred margin $margin');
    });

    testWidgets('photo screen collage + blur controls are wired', (
      tester,
    ) async {
      final dir = Directory.systemTemp.createTempSync('tongcut-photo-ui');
      addTearDown(() => dir.deleteSync(recursive: true));
      late File red;
      late File blue;
      await tester.runAsync(() async {
        red = await _writePng(
          dir,
          'red.png',
          width: 100,
          height: 60,
          draw: (canvas) => canvas.drawRect(
            const ui.Rect.fromLTWH(0, 0, 100, 60),
            ui.Paint()..color = const ui.Color(0xFFFF0000),
          ),
        );
        blue = await _writePng(
          dir,
          'blue.png',
          width: 100,
          height: 60,
          draw: (canvas) => canvas.drawRect(
            const ui.Rect.fromLTWH(0, 0, 100, 60),
            ui.Paint()..color = const ui.Color(0xFF0000FF),
          ),
        );
      });
      tester.view.physicalSize = const Size(900, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: PhotoScreen(
            store: DraftStore(Directory('${dir.path}/drafts')),
            filterLoader: () async => const [],
          ),
        ),
      );
      await tester.enterText(
        find.byKey(const Key('photo-path-field')),
        red.path,
      );
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('photo-load-button')));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('photo-collage-summary')), findsWidgets);

      await tester.scrollUntilVisible(
        find.byKey(const Key('photo-collage-path-field')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(
        find.byKey(const Key('photo-collage-path-field')),
        blue.path,
      );
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('photo-collage-add')));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('2 photos in a grid collage'), findsOneWidget);
      expect(find.byKey(const Key('photo-collage-cell-1')), findsOneWidget);
      expect(
        find.byKey(const Key('photo-collage-style-heroLeft')),
        findsOneWidget,
      );

      await tester.scrollUntilVisible(
        find.byKey(const Key('photo-background-blur')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      final slider = tester.widget<Slider>(
        find.byKey(const Key('photo-background-blur')),
      );
      slider.onChanged!(24);
      await tester.pumpAndSettle();
      expect(find.textContaining('Pick a crop aspect above'), findsOneWidget);
    });
  });

  test('real FFmpeg: filled slots export red/blue/green + xfade', () async {
    final encoder = _h264Encoder();
    if (encoder == null) {
      markTestSkipped('no ffmpeg/ffprobe + h264 encoder on this host');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('tongcut-slots');
    addTearDown(() => dir.delete(recursive: true));
    Future<String> makeClip(String name, String color) async {
      final path = '${dir.path}/$name.mp4';
      final r = await Process.run('ffmpeg', [
        '-y',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'color=c=$color:s=320x240:r=30:d=3',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:sample_rate=48000:d=3',
        '-c:v',
        encoder,
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        '-shortest',
        path,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      return path;
    }

    final red = await makeClip('red', 'red');
    final blue = await makeClip('blue', 'blue');
    final green = await makeClip('green', 'green');

    // Real gateway: probe + import into slots for real.
    final c = EditorController(project: _templateProject());
    addTearDown(c.dispose);
    final fade = motion.TransitionInstance(
      kind: motion.TransitionKind.dissolve,
      durationSeconds: 0.5,
      presetId: 'pack-fade-soft',
      xfadeOverride: 'fade',
    );
    expect(
      await c.importIntoTemplateSlot('slot-0', red, transitionOut: fade),
      isTrue,
      reason: c.status,
    );
    expect(
      await c.importIntoTemplateSlot('slot-1', blue, transitionOut: fade),
      isTrue,
      reason: c.status,
    );
    expect(
      await c.importIntoTemplateSlot('slot-2', green),
      isTrue,
      reason: c.status,
    );
    expect(c.filledTemplateSlotCount, 3);

    final outPath = '${dir.path}/out.mp4';
    final plan = planExport(
      project: c.project,
      bin: c.binById,
      preset: _preset(),
      tempOutputPath: outPath,
      videoEncoder: encoder,
    );
    expect(plan.args.join(' '), contains('xfade'));
    final r = await Process.run('ffmpeg', plan.args);
    expect(r.exitCode, 0, reason: '${r.stderr}');

    Future<({int r, int g, int b})> centreAt(double seconds) async {
      final f = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-ss',
        '$seconds',
        '-i',
        outPath,
        '-frames:v',
        '1',
        '-f',
        'rawvideo',
        '-pix_fmt',
        'rgb24',
        '-',
      ], stdoutEncoding: null);
      expect(f.exitCode, 0, reason: '${f.stderr}');
      final rgb = f.stdout as List<int>;
      final i = (120 * 320 + 160) * 3;
      return (r: rgb[i], g: rgb[i + 1], b: rgb[i + 2]);
    }

    final at1 = await centreAt(1);
    expect(at1.r, greaterThan(150), reason: 'slot 1 red $at1');
    expect(at1.b, lessThan(90));
    final at3 = await centreAt(2.5);
    expect(at3.b, greaterThan(120), reason: 'slot 2 blue $at3');
    expect(at3.r, lessThan(90));
    final at5 = await centreAt(4.5);
    expect(at5.g, greaterThan(90), reason: 'slot 3 green $at5');
    expect(at5.r, lessThan(90));
    // Inside the slot1->slot2 xfade window the frame mixes.
    final atCut = await centreAt(1.75);
    expect(atCut.r, greaterThan(40), reason: 'xfade mix $atCut');
    expect(atCut.b, greaterThan(40), reason: 'xfade mix $atCut');
  });
}
