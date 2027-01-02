import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/svg_sticker.dart';
import 'package:tongcut/home/template_catalog.dart' show loadStarterStickerShapeIds;
import 'package:tongcut/photo/photo_exporter.dart';
import 'package:tongcut_beauty/tongcut_beauty.dart' as beauty;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// SVG shape-sticker rendering: own-pack parser/painter, in-app PNG
/// rasterisation, editor preview layer parity, FFmpeg `overlay`
/// export compositing (real FFmpeg pixel proof when an H.264
/// encoder is present) and photo PNG export drawing.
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

core.Project _project() {
  final now = DateTime.utc(2026);
  return core.Project(
    id: 'svg1',
    name: 'SVG sticker',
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
        core.Track(
          id: 's',
          type: core.TrackType.sticker,
          name: 'Stickers',
          clips: [
            core.Clip(
              id: 'shape1',
              start: Duration.zero,
              duration: const Duration(seconds: 2),
              label: 'heart',
              properties: const {
                'stickerId': 'shape-heart',
                'stickerShapeId': 'heart',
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
  id: 'svg-test',
  label: '320x240',
  size: PlatformSize.landscape169,
  fps: 30,
  widthOverride: 320,
  heightOverride: 240,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('all 108 bundled shapes parse and rasterise with real pixels', () async {
    final shapeIds = await loadStarterStickerShapeIds();
    expect(shapeIds, hasLength(108));
    for (final id in shapeIds) {
      final svg = await loadSvgSticker(id);
      final art = parseSvgSticker(svg);
      expect(art.shapes, isNotEmpty, reason: id);
      final img = await _decode(await rasterizeSvgStickerPng(svg, sizePx: 120));
      expect(img.w, 120, reason: id);
      // Every shape paints a substantial opaque area, never blank.
      expect(_opaqueCount(img), greaterThan(300), reason: id);
      // Corners stay transparent (overlay-ready PNG).
      expect(_px(img, 1, 1).a, lessThan(40), reason: '$id corner');
    }
    // Heart fill is the pack colour #FFC53D at its centre.
    final heart = await _decode(
      await rasterizeSvgStickerPng(await loadSvgSticker('heart'), sizePx: 240),
    );
    final centre = _px(heart, 120, 130);
    expect(centre.a, greaterThan(200));
    expect(centre.r, greaterThan(230), reason: '$centre');
    expect(centre.g, inInclusiveRange(170, 220), reason: '$centre');
    expect(centre.b, lessThan(110), reason: '$centre');
  });

  test('parser fails closed on external/unknown SVG', () {
    expect(
      () => parseSvgSticker(
        '<svg viewBox="0 0 240 240"><image href="x.png"/></svg>',
      ),
      throwsFormatException,
    );
    expect(
      () =>
          parseSvgSticker('<svg viewBox="0 0 240 240"><filter id="f"/></svg>'),
      throwsFormatException,
    );
    expect(
      () => parseSvgSticker('<svg><circle cx="1" cy="1" r="1"/></svg>'),
      throwsFormatException,
    );
  });

  testWidgets('SvgStickerWidget paints the bundled artwork', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 120,
            height: 120,
            child: SvgStickerWidget(stickerId: 'star'),
          ),
        ),
      ),
    );
    // Asset load completes in real async; let it land, then pump.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('svg-sticker-star')), findsOneWidget);
    expect(find.byKey(const Key('svg-sticker-error-star')), findsNothing);
  });

  test('planner overlays the rasterised PNG; missing PNG warns', () async {
    final dir = await Directory.systemTemp.createTemp('tc-svg-');
    addTearDown(() => dir.delete(recursive: true));
    final pngPath = '${dir.path}/heart.png';
    await File(
      pngPath,
    ).writeAsBytes(await rasterizeSvgStickerPng(await loadSvgSticker('heart')));
    final plan = planExport(
      project: _project(),
      bin: {'base': _asset('/media/base.mp4')},
      preset: _preset(),
      tempOutputPath: '${dir.path}/out.mp4.part',
      stickerPngPaths: {'shape1': pngPath},
    );
    final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
    expect(plan.args, contains(pngPath));
    expect(graph, contains('scale=120:120'));
    expect(graph, contains("overlay=x=32:y=24:enable='between(t,0,2)'"));
    expect(plan.compositedClipIds, ['shape1']);
    // Preview lists the same layer export composites.
    final layers = previewLayersAt(_project(), const Duration(seconds: 1));
    expect(layers.map((l) => l.kind), ['base', 'sticker']);
    expect(layers.last.detail, 'svg-shape');
    // Without the PNG: warned, not composited, never silent.
    final bare = planExport(
      project: _project(),
      bin: {'base': _asset('/media/base.mp4')},
      preset: _preset(),
      tempOutputPath: '${dir.path}/out.mp4.part',
    );
    expect(bare.compositedClipIds, isEmpty);
    expect(bare.warnings.join(' '), contains('no rasterised PNG'));
  });

  test('real FFmpeg export burns the shape sticker (pixel proof)', () async {
    String? encoder;
    try {
      final enc = Process.runSync('ffmpeg', ['-hide_banner', '-encoders']);
      for (final name in ['libopenh264', 'libx264']) {
        if (enc.stdout.toString().contains(name)) encoder = name;
      }
    } catch (_) {}
    if (encoder == null) {
      markTestSkipped('no ffmpeg H.264 encoder on this host');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('tc-svg-ff-');
    addTearDown(() => dir.delete(recursive: true));
    final basePath = '${dir.path}/base.mp4';
    final gen = await Process.run('ffmpeg', [
      '-y',
      '-v',
      'error',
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
    final pngPath = '${dir.path}/heart.png';
    await File(
      pngPath,
    ).writeAsBytes(await rasterizeSvgStickerPng(await loadSvgSticker('heart')));
    final outPath = '${dir.path}/out.mp4';
    final plan = planExport(
      project: _project(),
      bin: {'base': _asset(basePath)},
      preset: _preset(),
      tempOutputPath: outPath,
      videoEncoder: encoder,
      stickerPngPaths: {'shape1': pngPath},
    );
    final run = await Process.run('ffmpeg', [
      '-y',
      '-v',
      'error',
      ...plan.args,
    ]);
    expect(run.exitCode, 0, reason: '${run.stderr}');
    // Extract a frame at t=1 and check heart-colour pixels inside
    // the sticker box (x 32..152, y 24..144) over the black base.
    final framePath = '${dir.path}/frame.png';
    final grab = await Process.run('ffmpeg', [
      '-y',
      '-v',
      'error',
      '-ss',
      '1',
      '-i',
      outPath,
      '-frames:v',
      '1',
      framePath,
    ]);
    expect(grab.exitCode, 0, reason: '${grab.stderr}');
    final img = await _decode(await File(framePath).readAsBytes());
    var heartPixels = 0;
    for (var y = 24; y < 144; y++) {
      for (var x = 32; x < 152; x++) {
        final p = _px(img, x, y);
        if (p.r > 200 && p.g > 140 && p.g < 230 && p.b < 120) heartPixels++;
      }
    }
    expect(heartPixels, greaterThan(1000), reason: 'heart burned in');
    final outside = _px(img, 300, 220);
    expect(outside.r, lessThan(40), reason: 'base stays black: $outside');
  });

  test('photo export draws the shape sticker; unknown id refuses', () async {
    final dir = await Directory.systemTemp.createTemp('tc-svg-photo-');
    addTearDown(() => dir.delete(recursive: true));
    // Solid black 100x100 source PNG via the rasteriser's canvas path.
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
      const Rect.fromLTWH(0, 0, 100, 100),
      Paint()..color = const Color(0xFF000000),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(100, 100);
    picture.dispose();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final source = File('${dir.path}/src.png')
      ..writeAsBytesSync(data!.buffer.asUint8List());
    final session = beauty.PhotoEditSession(
      imageRef: source.path,
      imageWidth: 100,
      imageHeight: 100,
      stickers: const [
        beauty.PhotoSticker(
          id: 'sticker-1',
          assetId: 'heart',
          bounds: beauty.NormRect(0.25, 0.25, 0.5, 0.5),
        ),
      ],
    );
    final result = await const PhotoExporter().export(
      session: session,
      outputDir: Directory('${dir.path}/out'),
    );
    expect(result.warnings.join(' '), isNot(contains('not drawn')));
    final img = await _decode(await result.file.readAsBytes());
    final centre = _px(img, 50, 52);
    expect(centre.r, greaterThan(220), reason: 'heart drawn: $centre');
    expect(centre.b, lessThan(120), reason: '$centre');
    await expectLater(
      const PhotoExporter().export(
        session: beauty.PhotoEditSession(
          imageRef: source.path,
          imageWidth: 100,
          imageHeight: 100,
          stickers: const [
            beauty.PhotoSticker(
              id: 'sticker-2',
              assetId: 'not-ours',
              bounds: beauty.NormRect(0.25, 0.25, 0.5, 0.5),
            ),
          ],
        ),
        outputDir: Directory('${dir.path}/out2'),
      ),
      throwsA(isA<PhotoExportException>()),
    );
  });
}
