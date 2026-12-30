import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/native_media_bridge.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut/screens/media_picker_screen.dart';
import 'package:tongcut_export/tongcut_export.dart';

/// Slice 19 design renders from the ACTUAL code (opt-in, like
/// design_screenshots_test.dart): picker grid, editor empty and
/// editor clip-selected at phone sizes. Headless widget renders,
/// not device screenshots; media thumbnails/preview frames are the
/// fake gateway's 1x1 PNG, labelled synthetic by the harness name.
///
///   TONGCUT_SCREENSHOT_DIR=DIR flutter test test/ux_screenshots_test.dart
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
        'width': 1080,
        'height': 1920,
        'pix_fmt': 'yuv420p',
        'r_frame_rate': '30/1',
        'avg_frame_rate': '30/1',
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
  }) async => outputPath;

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
  }) => ExportRun(Future.value(0), () {});
}

class _FakeBridge implements NativeMediaBridge {
  @override
  Future<List<String>> pickMedia({required bool gallery}) async => [
    '/picked/holiday.mp4',
    '/picked/dance.mp4',
    '/picked/photo.jpg',
    '/picked/ride.mp4',
    '/picked/family.mp4',
    '/picked/sunset.jpg',
  ];
  @override
  Future<String> publishExport(String p, String n) async => 'content://fake';
  @override
  Future<String> publishPhoto(String p, String n) async => 'content://fake';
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

void main() {
  final outDir = Platform.environment['TONGCUT_SCREENSHOT_DIR'];
  final skip = outDir == null || outDir.isEmpty
      ? 'set TONGCUT_SCREENSHOT_DIR to capture design screenshots'
      : null;

  setUpAll(() async {
    if (skip != null) return;
    TestWidgetsFlutterBinding.ensureInitialized();
    Future<void> load(String family, List<String> assets) async {
      final loader = FontLoader(family);
      for (final asset in assets) {
        loader.addFont(rootBundle.load(asset));
      }
      await loader.load();
    }

    final manifest =
        jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
    for (final entry in manifest.cast<Map<String, Object?>>()) {
      await load(entry['family']! as String, [
        for (final font
            in (entry['fonts']! as List).cast<Map<String, Object?>>())
          font['asset']! as String,
      ]);
    }
    await load('Noto Sans', [
      'assets/fonts/NotoSans-Regular.ttf',
      'assets/fonts/NotoSans-Bold.ttf',
    ]);
    await load('Roboto', [
      'assets/fonts/NotoSans-Regular.ttf',
      'assets/fonts/NotoSans-Bold.ttf',
    ]);
    Directory(outDir!).createSync(recursive: true);
  });

  Future<void> capture(
    WidgetTester tester,
    String name,
    Size size,
    Widget home, {
    Future<void> Function(WidgetTester)? act,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const Key('screenshot-boundary'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: tongCutTheme(fontFamily: 'Noto Sans').copyWith(
            textTheme: tongCutTheme(fontFamily: 'Noto Sans').textTheme
                .apply(fontFamily: 'Noto Sans'),
            filledButtonTheme: FilledButtonThemeData(
              style: FilledButton.styleFrom(
                textStyle: const TextStyle(
                  fontFamily: 'Noto Sans',
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          builder: (context, child) => DefaultTextStyle.merge(
            style: const TextStyle(fontFamily: 'Noto Sans'),
            child: child ?? const SizedBox.shrink(),
          ),
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (act != null) await act(tester);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const Key('screenshot-boundary')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 3);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('$outDir/$name.png');
      await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
      // ignore: avoid_print
      print('screenshot ${file.path} ${image.width}x${image.height}');
      image.dispose();
    });
  }

  EditorController controller() =>
      EditorController(gateway: _FakeGateway(), nativeBridge: _FakeBridge());

  testWidgets('picker grid 390x844@3 (1170x2532)', (tester) async {
    final c = controller();
    addTearDown(c.dispose);
    await capture(
      tester,
      'ux19-picker-1170x2532',
      const Size(390, 844),
      MediaPickerScreen(controller: c),
      act: (t) async {
        await t.tap(find.byKey(const Key('picker-gallery')));
        await t.pumpAndSettle();
      },
    );
  }, skip: skip != null);

  testWidgets('editor empty 360x800@3 and 390x844@3', (tester) async {
    final c = controller();
    addTearDown(c.dispose);
    await capture(
      tester,
      'ux19-editor-empty-1080x2400',
      const Size(360, 800),
      EditorScreen(controller: c),
    );
    await capture(
      tester,
      'ux19-editor-empty-1170x2532',
      const Size(390, 844),
      EditorScreen(controller: c),
    );
  }, skip: skip != null);

  testWidgets('editor clip-selected 390x844@3 (1170x2532)', (tester) async {
    final c = controller();
    addTearDown(c.dispose);
    await c.importPickedPaths(['/picked/holiday.mp4', '/picked/dance.mp4']);
    await capture(
      tester,
      'ux19-editor-selected-1170x2532',
      const Size(390, 844),
      EditorScreen(controller: c),
    );
  }, skip: skip != null);
}
