import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/animated_sticker.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/tool_sheets.dart' show showStickersSheet;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// Animated stickers (slice 12, blueprint 5.13): own declarative
/// keyframed format (fail-closed parser), deterministic
/// frame-at-time evaluation shared by sheet/preview/export,
/// starter set licence-recorded in the pack manifest, undoable
/// add/loop controls, export frame-sequence overlay (real FFmpeg
/// pixel proof when an H.264 encoder is present), missing-sequence
/// refusal. Device rendering/export: NOT RUN (host evidence only).
Future<({int w, int h, Uint8List rgba})> _decode(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final out = (
    w: frame.image.width,
    h: frame.image.height,
    rgba: data!.buffer.asUint8List(),
  );
  frame.image.dispose();
  codec.dispose();
  return out;
}

({int r, int g, int b, int a}) _px(
  ({int w, int h, Uint8List rgba}) img,
  int x,
  int y,
) {
  final i = (y * img.w + x) * 4;
  return (
    r: img.rgba[i],
    g: img.rgba[i + 1],
    b: img.rgba[i + 2],
    a: img.rgba[i + 3],
  );
}

int _opaqueCount(({int w, int h, Uint8List rgba}) img) {
  var n = 0;
  for (var i = 3; i < img.rgba.length; i += 4) {
    if (img.rgba[i] > 200) n++;
  }
  return n;
}

String _doc({
  Map<String, Object?> overrides = const {},
  List<Object?>? elements,
}) {
  final doc = <String, Object?>{
    'format': 'tongcut-animated-sticker',
    'version': 1,
    'id': 'test-sticker',
    'name': 'Test',
    'kind': 'sticker',
    'category': 'general',
    'durationMs': 1000,
    'loopMode': 'loop',
    'viewBox': 240,
    'elements':
        elements ??
        [
          {
            'id': 'dot',
            'shape': 'circle',
            'cx': 120,
            'cy': 120,
            'rx': 40,
            'fill': '#FF0000',
            'pivot': [120, 120],
            'keyframes': [
              {'t': 0, 'dx': -40, 'easing': 'easeInOut'},
              {'t': 0.5, 'dx': 40, 'opacity': 0.5, 'easing': 'linear'},
              {'t': 1, 'dx': -40},
            ],
          },
        ],
    ...overrides,
  };
  return jsonEncode(doc);
}

core.Project _project({bool animated = true}) {
  final now = DateTime.utc(2026, 12, 29);
  return core.Project(
    id: 'anim1',
    name: 'Animated sticker',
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
              duration: const Duration(seconds: 2),
              mediaId: 'base',
              label: 'Base',
            ),
          ],
        ),
        if (animated)
          core.Track(
            id: 's',
            type: core.TrackType.sticker,
            name: 'Stickers',
            clips: [
              core.Clip(
                id: 'anim1',
                start: Duration.zero,
                duration: const Duration(seconds: 2),
                label: 'Bounce Arrow',
                properties: const {
                  'stickerId': 'anim-bounce-arrow',
                  'stickerAnimId': 'bounce-arrow',
                  'stickerAnimLoop': 'loop',
                  'stickerSizeFraction': 0.5,
                  'textX': 0.1,
                  'textY': 0.1,
                },
              ),
            ],
          ),
      ],
    ),
    createdAt: now,
    modifiedAt: now,
  );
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
    'format': {'format_name': 'mov,mp4', 'duration': '2.000000'},
  }),
  id: 'base',
  uri: uri,
  importedAt: DateTime.utc(2026),
);

ExportPreset _preset() => ExportPreset(
  id: 'anim-test',
  label: '320x240',
  size: PlatformSize.landscape169,
  fps: 30,
  widthOverride: 320,
  heightOverride: 240,
);

class _FakeGateway extends MediaGateway {
  @override
  String? get exportVideoEncoder => null;

  static String probeJsonFor(String path) {
    final audioOnly = path.endsWith('.mp3');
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
            'duration': '6.000000',
            'disposition': {'attached_pic': 0},
          },
        {
          'index': audioOnly ? 0 : 1,
          'codec_name': audioOnly ? 'mp3' : 'aac',
          'codec_type': 'audio',
          'sample_rate': '48000',
          'channels': 2,
          'duration': '6.000000',
          'disposition': {'attached_pic': 0},
        },
      ],
      'format': {
        'format_name': audioOnly ? 'mp3' : 'mov,mp4',
        'duration': '6.000000',
        'size': '123456',
      },
    });
  }

  static final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGN48aj8PwAIOANBjJBr7AAAAABJRU5ErkJggg==',
  );

  @override
  Future<String> probeJson(String path) async => probeJsonFor(path);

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'starter set: 20 own stickers parse, licence-recorded, rasterise',
    () async {
      expect(kAnimatedStickerIds, hasLength(20));
      final manifest = jsonDecode(
        File('../../assets/starter/manifest.json').readAsStringSync(),
      ) as Map<String, Object?>;
      expect(manifest['version'], '1.7.0');
      final assets = (manifest['assets'] as List).cast<Map<String, Object?>>();
      for (final id in kAnimatedStickerIds) {
        final sticker = await loadAnimatedSticker(id);
        expect(sticker.id, id);
        expect(sticker.elements, isNotEmpty, reason: id);
        expect(sticker.duration.inMilliseconds, inInclusiveRange(100, 30000));
        final record = assets.singleWhere(
          (a) => a['id'] == 'sticker-anim-$id',
          orElse: () => throw StateError('no manifest record for $id'),
        );
        expect(record['file'], 'stickers/anim-$id.json');
        // Licence records are deduplicated in the manifest's
        // shared licenceRecords table; resolve this asset's ref.
        final licence =
            ((manifest['licenceRecords']! as List)[record['licenceRef']! as int]
                    as Map)
                .cast<String, Object?>();
        expect(licence['licence'], 'MIT', reason: id);
        expect(licence['redistributeInApp'], isTrue, reason: id);
        expect(licence['useInUserExports'], isTrue, reason: id);
        // Mid-loop frame paints real pixels, corners transparent.
        final img = await _decode(
          await rasterizeAnimatedStickerPng(
            sticker,
            sticker.duration ~/ 3,
            sizePx: 160,
          ),
        );
        expect(_opaqueCount(img), greaterThan(150), reason: id);
        expect(_px(img, 1, 1).a, lessThan(40), reason: '$id corner');
      }
      await expectLater(loadAnimatedSticker('nope'), throwsFormatException);
    },
  );

  test('parser fails closed on anything outside the format', () {
    final good = parseAnimatedSticker(_doc());
    expect(good.id, 'test-sticker');
    final bad = <String, String>{
      'not json': '{nope',
      'wrong format': _doc(overrides: {'format': 'lottie'}),
      'wrong version': _doc(overrides: {'version': 2}),
      'unknown doc key': _doc(overrides: {'script': 'x'}),
      'bad loop mode': _doc(overrides: {'loopMode': 'bounce'}),
      'duration too long': _doc(overrides: {'durationMs': 99999}),
      'external ref in name': _doc(overrides: {'name': 'http://x/y'}),
      'unknown shape': _doc(
        elements: [
          {
            'id': 'a',
            'shape': 'image',
            'fill': '#FF0000',
            'keyframes': [
              {'t': 0},
            ],
          },
        ],
      ),
      'unknown element key': _doc(
        elements: [
          {
            'id': 'a',
            'shape': 'circle',
            'rx': 10,
            'fill': '#FF0000',
            'href': 'x.png',
            'keyframes': [
              {'t': 0},
            ],
          },
        ],
      ),
      'bad colour': _doc(
        elements: [
          {
            'id': 'a',
            'shape': 'circle',
            'rx': 10,
            'fill': 'url(#g)',
            'keyframes': [
              {'t': 0},
            ],
          },
        ],
      ),
      'unsorted keyframes': _doc(
        elements: [
          {
            'id': 'a',
            'shape': 'circle',
            'rx': 10,
            'fill': '#FF0000',
            'keyframes': [
              {'t': 0.5},
              {'t': 0.25},
            ],
          },
        ],
      ),
      'keyframe t out of range': _doc(
        elements: [
          {
            'id': 'a',
            'shape': 'circle',
            'rx': 10,
            'fill': '#FF0000',
            'keyframes': [
              {'t': 1.5},
            ],
          },
        ],
      ),
      'unknown easing': _doc(
        elements: [
          {
            'id': 'a',
            'shape': 'circle',
            'rx': 10,
            'fill': '#FF0000',
            'keyframes': [
              {'t': 0, 'easing': 'springy'},
            ],
          },
        ],
      ),
      'script text': _doc(
        elements: [
          {
            'id': 'a',
            'shape': 'text',
            'text': '<script>x</script>',
            'fill': '#FF0000',
            'keyframes': [
              {'t': 0},
            ],
          },
        ],
      ),
      'unbundled font': _doc(
        elements: [
          {
            'id': 'a',
            'shape': 'text',
            'text': 'HI',
            'fontId': 'comic-sans',
            'fill': '#FF0000',
            'keyframes': [
              {'t': 0},
            ],
          },
        ],
      ),
      'zero geometry': _doc(
        elements: [
          {
            'id': 'a',
            'shape': 'circle',
            'rx': 0,
            'fill': '#FF0000',
            'keyframes': [
              {'t': 0},
            ],
          },
        ],
      ),
      'no elements': _doc(elements: const []),
    };
    for (final entry in bad.entries) {
      expect(
        () => parseAnimatedSticker(entry.value),
        throwsFormatException,
        reason: entry.key,
      );
    }
  });

  test('frame-at-time: easing, loop modes, determinism', () {
    final sticker = parseAnimatedSticker(_doc());
    double dxAt(int ms, [AnimStickerLoopMode? mode]) => evaluateAnimatedSticker(
      sticker,
      Duration(milliseconds: ms),
      loopMode: mode,
    ).single.dx;
    expect(dxAt(0), -40);
    // easeInOut midpoint of -40 -> 40 is exactly 0.
    expect(dxAt(250), closeTo(0, 1e-9));
    expect(dxAt(500), 40);
    expect(
      evaluateAnimatedSticker(
        sticker,
        const Duration(milliseconds: 500),
      ).single.opacity,
      0.5,
    );
    // Loop wraps; ping-pong mirrors; once holds the last frame.
    expect(dxAt(1250), dxAt(250));
    expect(dxAt(1250, AnimStickerLoopMode.pingPong), dxAt(750));
    expect(dxAt(2000, AnimStickerLoopMode.pingPong), dxAt(0));
    expect(dxAt(5000, AnimStickerLoopMode.once), dxAt(1000));
    expect(dxAt(-500), dxAt(0));
    // Deterministic: same instant, same frame, every call.
    final a = evaluateAnimatedSticker(
      sticker,
      const Duration(milliseconds: 333),
    );
    final b = evaluateAnimatedSticker(
      sticker,
      const Duration(milliseconds: 333),
    );
    expect(a.single.dx, b.single.dx);
    expect(a.single.opacity, b.single.opacity);
    // Step easing holds then jumps (countdown numbers rely on it).
    expect(AnimStickerEasing.step.apply(0.99), 0);
    expect(AnimStickerEasing.step.apply(1), 1);
  });

  test('export sequence frames are the preview frames at i/fps', () async {
    final sticker = await loadAnimatedSticker('bounce-arrow');
    expect(animatedStickerExportFrameCount(const Duration(seconds: 2), 30), 60);
    expect(
      animatedStickerExportFrameCount(const Duration(milliseconds: 100), 30),
      3,
    );
    expect(
      () => animatedStickerExportFrameCount(const Duration(hours: 1), 60),
      throwsStateError,
    );
    final frames = await rasterizeAnimatedStickerSequence(
      sticker,
      clipDuration: const Duration(seconds: 1),
      fps: 10,
      sizePx: 120,
    );
    expect(frames, hasLength(10));
    // Frame i byte-identical to the single-frame raster (preview
    // paint path) at i/fps.
    for (final i in [0, 3, 9]) {
      final single = await rasterizeAnimatedStickerPng(
        sticker,
        Duration(milliseconds: i * 100),
        sizePx: 120,
      );
      expect(frames[i], single, reason: 'frame $i');
    }
    // The arrow really moves: frame 0 (raised) differs from the
    // landed frame, and its opaque centroid moves down.
    Future<double> centroidY(Uint8List png) async {
      final img = await _decode(png);
      var sum = 0.0;
      var n = 0;
      for (var y = 0; y < img.h; y++) {
        for (var x = 0; x < img.w; x++) {
          if (_px(img, x, y).a > 200) {
            sum += y;
            n++;
          }
        }
      }
      return sum / n;
    }

    expect(await centroidY(frames[4]), greaterThan(await centroidY(frames[0])));
  });

  test('planner overlays frame sequence; missing sequence refuses', () async {
    final dir = await Directory.systemTemp.createTemp('tc-anim-');
    addTearDown(() => dir.delete(recursive: true));
    final sticker = await loadAnimatedSticker('bounce-arrow');
    final frames = await rasterizeAnimatedStickerSequence(
      sticker,
      clipDuration: const Duration(seconds: 2),
      fps: 30,
    );
    for (var i = 0; i < frames.length; i++) {
      await File('${dir.path}/frame-${i.toString().padLeft(4, '0')}.png')
          .writeAsBytes(frames[i]);
    }
    final plan = planExport(
      project: _project(),
      bin: {'base': _asset('/media/base.mp4')},
      preset: _preset(),
      tempOutputPath: '${dir.path}/out.mp4.part',
      animatedStickerSequences: {
        'anim1': AnimatedStickerSequenceInput(
          patternPath: '${dir.path}/frame-%04d.png',
          fps: 30,
          frameCount: frames.length,
        ),
      },
    );
    expect(plan.args, contains('${dir.path}/frame-%04d.png'));
    final framerateAt = plan.args.indexOf('-framerate');
    expect(plan.args[framerateAt + 1], '30');
    final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
    expect(graph, contains('scale=120:120'));
    expect(graph, contains("overlay=x=32:y=24:enable='between(t,0,2)'"));
    expect(plan.compositedClipIds, ['anim1']);
    // Preview lists the same layer export composites.
    final layers = previewLayersAt(_project(), const Duration(seconds: 1));
    expect(layers.map((l) => l.kind), ['base', 'sticker']);
    expect(layers.last.detail, 'animated:bounce-arrow');
    // Missing sequence: refuse, never silent static/drop.
    expect(
      () => planExport(
        project: _project(),
        bin: {'base': _asset('/media/base.mp4')},
        preset: _preset(),
        tempOutputPath: '${dir.path}/out.mp4.part',
      ),
      throwsStateError,
    );
  });

  test('controller add + loop change are undoable; project round-trips', () {
    final controller = EditorController(gateway: _FakeGateway());
    addTearDown(controller.dispose);
    final clip = controller.addAnimatedStickerClip(
      animId: 'pulse-heart',
      label: 'Pulse Heart',
      loopMode: AnimStickerLoopMode.pingPong,
      duration: const Duration(seconds: 4),
    );
    expect(clip.properties['stickerAnimId'], 'pulse-heart');
    expect(clip.properties['stickerAnimLoop'], 'pingPong');
    expect(clip.duration, const Duration(seconds: 4));
    expect(
      controller.animatedStickerLoopOf(clip.id),
      AnimStickerLoopMode.pingPong,
    );
    controller.setAnimatedStickerLoop(clip.id, AnimStickerLoopMode.once);
    expect(controller.animatedStickerLoopOf(clip.id), AnimStickerLoopMode.once);
    controller.undo();
    expect(
      controller.animatedStickerLoopOf(clip.id),
      AnimStickerLoopMode.pingPong,
    );
    // Project format round-trip keeps sticker id + animation params.
    final encoded = core.TongcutFormat().encodeToString(controller.project);
    final decoded = core.TongcutFormat().decodeString(encoded);
    final roundTripped = decoded.timeline.clipById(clip.id)!;
    expect(roundTripped.properties['stickerAnimId'], 'pulse-heart');
    expect(roundTripped.properties['stickerAnimLoop'], 'pingPong');
    controller.undo();
    expect(controller.clipsOfType(core.TrackType.sticker), isEmpty);
    controller.redo();
    expect(controller.clipsOfType(core.TrackType.sticker), hasLength(1));
    expect(
      // Malformed ids (path traversal shape) are refused; a
      // well-formed installed-pack id is accepted here and
      // resolved fail-closed at preview/export (slice D).
      () => controller.addAnimatedStickerClip(animId: '../nope', label: 'Nope'),
      throwsArgumentError,
    );
    // Old projects (no animated stickers) load unchanged.
    final old = core.TongcutFormat().decodeString(
      core.TongcutFormat().encodeToString(_project(animated: false)),
    );
    expect(old.timeline.tracks, hasLength(1));
  });

  testWidgets('sheet shows live animated previews and adds a clip', (
    tester,
  ) async {
    final controller = EditorController(
      gateway: _FakeGateway(),
      project: _project(animated: false),
    );
    addTearDown(controller.dispose);
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => showStickersSheet(context, controller),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    // Live previews keep scheduling frames: pump fixed durations,
    // never pumpAndSettle, while the sheet is open.
    for (
      var i = 0;
      i < 50 &&
          find
              .byKey(const Key('anim-sticker-add-bounce-arrow'))
              .evaluate()
              .isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(const Key('anim-sticker-note')), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const Key('anim-sticker-add-bounce-arrow')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    // The preview is live: its painter advances with pumped time.
    for (
      var i = 0;
      i < 50 &&
          find
              .descendant(
                of: find.byKey(const Key('anim-sticker-add-bounce-arrow')),
                matching: find.byType(CustomPaint),
              )
              .evaluate()
              .isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    CustomPaint paintOf() => tester.widget<CustomPaint>(
      find.descendant(
        of: find.byKey(const Key('anim-sticker-add-bounce-arrow')),
        matching: find.byType(CustomPaint),
      ),
    );
    final firstPainter = paintOf().painter;
    await tester.pump(const Duration(milliseconds: 400));
    expect(identical(paintOf().painter, firstPainter), isFalse);
    // Choose ping-pong, then tap the sticker to add it.
    await tester.ensureVisible(
      find.byKey(const Key('anim-sticker-loop-pingPong')),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const Key('anim-sticker-loop-pingPong')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.ensureVisible(
      find.byKey(const Key('anim-sticker-add-bounce-arrow')),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const Key('anim-sticker-add-bounce-arrow')));
    await tester.pumpAndSettle();
    final clips = controller.clipsOfType(core.TrackType.sticker);
    expect(clips, hasLength(1));
    expect(clips.single.properties['stickerAnimId'], 'bounce-arrow');
    expect(clips.single.properties['stickerAnimLoop'], 'pingPong');
  });

  testWidgets('preview widget paints the playhead instant; error is labelled', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 120,
            height: 120,
            child: AnimatedStickerWidget(
              stickerId: 'pulse-heart',
              localTime: Duration(milliseconds: 180),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    expect(find.byKey(const Key('anim-sticker-pulse-heart')), findsOneWidget);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 120,
            height: 120,
            child: AnimatedStickerWidget(stickerId: 'nope'),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(find.byKey(const Key('anim-sticker-error-nope')), findsOneWidget);
  });

  test('real FFmpeg export burns animated frames (pixel proof)', () async {
    String? encoder;
    try {
      final enc = Process.runSync('ffmpeg', ['-hide_banner', '-encoders']);
      if ('${enc.stdout}'.contains('libopenh264')) encoder = 'libopenh264';
      if (encoder == null && '${enc.stdout}'.contains('libx264')) {
        encoder = 'libx264';
      }
    } on ProcessException {
      encoder = null;
    }
    if (encoder == null) {
      markTestSkipped('no ffmpeg H.264 encoder on this host');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('tc-anim-ff-');
    addTearDown(() => dir.delete(recursive: true));
    final basePath = '${dir.path}/base.mp4';
    final gen = await Process.run('ffmpeg', [
      '-y',
      '-f',
      'lavfi',
      '-i',
      'color=c=black:s=320x240:r=30:d=2',
      '-f',
      'lavfi',
      '-i',
      'anullsrc=r=48000:cl=stereo',
      '-t',
      '2',
      '-c:v',
      encoder,
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'aac',
      basePath,
    ]);
    expect(gen.exitCode, 0, reason: '${gen.stderr}');
    final sticker = await loadAnimatedSticker('bounce-arrow');
    final frames = await rasterizeAnimatedStickerSequence(
      sticker,
      clipDuration: const Duration(seconds: 2),
      fps: 30,
    );
    for (var i = 0; i < frames.length; i++) {
      await File('${dir.path}/frame-${i.toString().padLeft(4, '0')}.png')
          .writeAsBytes(frames[i]);
    }
    final outPath = '${dir.path}/out.mp4';
    final plan = planExport(
      project: _project(),
      bin: {'base': _asset(basePath)},
      preset: _preset(),
      tempOutputPath: outPath,
      videoEncoder: encoder,
      animatedStickerSequences: {
        'anim1': AnimatedStickerSequenceInput(
          patternPath: '${dir.path}/frame-%04d.png',
          fps: 30,
          frameCount: frames.length,
        ),
      },
    );
    final run = await Process.run('ffmpeg', plan.args);
    expect(run.exitCode, 0, reason: '${run.stderr}');
    // Grab two instants: arrow raised (t=0.05) vs landed (t=0.4 of
    // the 0.9s loop). Matte-lemon pixel centroid must move down.
    Future<double> lemonCentroidY(String at) async {
      final pngPath = '${dir.path}/grab-$at.png';
      final grab = await Process.run('ffmpeg', [
        '-y',
        '-ss',
        at,
        '-i',
        outPath,
        '-frames:v',
        '1',
        pngPath,
      ]);
      expect(grab.exitCode, 0, reason: '${grab.stderr}');
      final img = await _decode(await File(pngPath).readAsBytes());
      var sum = 0.0;
      var n = 0;
      for (var y = 0; y < img.h; y++) {
        for (var x = 0; x < img.w; x++) {
          final p = _px(img, x, y);
          // Matte Lemon #E8E277, allowing encode slack.
          if (p.r > 180 && p.g > 180 && p.b < 170) {
            sum += y;
            n++;
          }
        }
      }
      expect(n, greaterThan(200), reason: 'lemon pixels at $at');
      return sum / n;
    }

    final raised = await lemonCentroidY('0.05');
    final landed = await lemonCentroidY('0.40');
    expect(landed, greaterThan(raised + 4));
  });
}
