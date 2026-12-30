import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/native_media_bridge.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut/screens/media_picker_screen.dart';
import 'package:tongcut_export/tongcut_export.dart';

/// Slice 19 UX audit tap-through: picker-first flow, icon-first
/// bottom bar (every tool tapped), contextual clip toolbar, and
/// phone-size layout with no overflow. Fake gateway/bridge only —
/// widget tree, controller and import validation are real. Real
/// device picker: NOT RUN (see AUDIT.md).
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
  }) => ExportRun(Future.value(0), () {});
}

class _FakeBridge implements NativeMediaBridge {
  _FakeBridge(this.picked);
  List<String> picked;
  bool? lastGallery;

  @override
  Future<List<String>> pickMedia({required bool gallery}) async {
    lastGallery = gallery;
    return picked;
  }

  @override
  Future<String> publishExport(String path, String displayName) async =>
      'content://fake/$displayName';
  @override
  Future<String> publishPhoto(String path, String displayName) async =>
      'content://fake/$displayName';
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
  late _FakeBridge bridge;
  late EditorController controller;

  setUp(() {
    bridge = _FakeBridge([
      '/picked/first.mp4',
      '/picked/second.mp4',
      '/picked/third.jpg',
    ]);
    controller = EditorController(
      gateway: _FakeGateway(),
      nativeBridge: bridge,
    );
  });
  tearDown(() => controller.dispose());

  Future<void> pumpAt(WidgetTester tester, Size size, Widget home) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: tongCutTheme(), home: home));
    await tester.pumpAndSettle();
  }

  testWidgets('picker: gallery grid, order badges renumber, Add in order', (
    tester,
  ) async {
    bool? result;
    await pumpAt(
      tester,
      const Size(360, 800),
      Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              key: const Key('open-picker'),
              onPressed: () async {
                result = await Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => MediaPickerScreen(controller: controller),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-picker')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('picker-empty')), findsOneWidget);
    expect(find.byKey(const Key('picker-add')), findsOneWidget);

    await tester.tap(find.byKey(const Key('picker-gallery')));
    await tester.pumpAndSettle();
    expect(bridge.lastGallery, isTrue);
    expect(find.byKey(const Key('picker-grid')), findsOneWidget);
    // Fresh picks selected in pick order: badges 1,2,3.
    for (final (id, badge) in [
      ('/picked/first.mp4', '1'),
      ('/picked/second.mp4', '2'),
      ('/picked/third.jpg', '3'),
    ]) {
      expect(
        find.descendant(
          of: find.byKey(Key('picker-badge-$id')),
          matching: find.text(badge),
        ),
        findsOneWidget,
      );
    }
    expect(find.text('Add (3)'), findsOneWidget);

    // Deselect first, reselect it: it moves to the end (badge 3).
    await tester.tap(find.byKey(const Key('picker-item-/picked/first.mp4')));
    await tester.pumpAndSettle();
    expect(find.text('Add (2)'), findsOneWidget);
    await tester.tap(find.byKey(const Key('picker-item-/picked/first.mp4')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const Key('picker-badge-/picked/first.mp4')),
        matching: find.text('3'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('picker-add')));
    await tester.pumpAndSettle();
    expect(result, isTrue);
    expect(controller.videoTrack!.clips.map((c) => c.label).toList(), [
      'second.mp4',
      'third.jpg',
      'first.mp4',
    ], reason: 'timeline order follows badge order');
  });

  testWidgets('editor empty at 360x800: big Add, no ratio row, no split', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const Size(360, 800),
      EditorScreen(controller: controller),
    );
    expect(find.byKey(const Key('add-media-button')), findsOneWidget);
    expect(find.text('Add media'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '9:16'), findsNothing);
    expect(find.byKey(const Key('split-button')), findsNothing);
    expect(find.byKey(const Key('clip-toolbar')), findsNothing);
    expect(find.byKey(const Key('add-clip-button')), findsOneWidget);
    expect(find.byKey(const Key('bottom-toolbar')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Timeline + opens the picker.
    await tester.tap(find.byKey(const Key('add-clip-button')));
    await tester.pumpAndSettle();
    expect(find.byType(MediaPickerScreen), findsOneWidget);
    await tester.tap(find.byKey(const Key('picker-back')));
    await tester.pumpAndSettle();
    expect(find.byType(MediaPickerScreen), findsNothing);
  });

  testWidgets('every bottom tool tapped (no clip, then clip selected)', (
    tester,
  ) async {
    await controller.importPickedPaths(['/picked/first.mp4']);
    await pumpAt(
      tester,
      const Size(360, 800),
      EditorScreen(controller: controller),
    );

    Future<void> tapTool(String id) async {
      final finder = find.byKey(Key('tool-$id'));
      await tester.scrollUntilVisible(
        finder,
        80,
        scrollable: find.descendant(
          of: find.byKey(const Key('bottom-toolbar')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(finder);
      // Some sheets animate continuously; bounded pumps, no settle.
      await tester.pump(const Duration(milliseconds: 600));
    }

    Future<void> closeSheet() async {
      await tester.tapAt(const Offset(180, 24));
      await tester.pump(const Duration(milliseconds: 600));
    }

    // Clip auto-selected on import: contextual toolbar present.
    expect(find.byKey(const Key('clip-toolbar')), findsOneWidget);
    expect(find.byKey(const Key('split-button')), findsOneWidget);

    final sheets = <String, String>{
      'edit': 'motion-sheet',
      'audio': 'audio-sheet',
      'text': 'text-sheet',
      'overlay': 'stickers-sheet',
      'effects': 'effects-sheet',
      'filters': 'colour-sheet',
      'adjust': 'colour-sheet',
      'captions': 'captions-sheet',
      'canvas': 'canvas-sheet',
      'template': 'template-slot-sheet',
    };
    for (final entry in sheets.entries) {
      await tapTool(entry.key);
      expect(
        find.byKey(Key(entry.value)),
        findsOneWidget,
        reason: '${entry.key} opens ${entry.value}',
      );
      if (entry.key == 'canvas') {
        // Ratio lives here now, not in a permanent row.
        expect(find.byKey(const Key('canvas-ratio-9:16')), findsOneWidget);
      }
      await closeSheet();
      expect(find.byKey(Key(entry.value)), findsNothing, reason: entry.key);
    }

    // Beauty opens its panel over the selected clip.
    await tapTool('beauty');
    expect(find.text('Beauty'), findsWidgets);
    await closeSheet();

    // Export path opens the real dialog.
    await tester.tap(find.byKey(const Key('export-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('export-confirm')), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('contextual toolbar: split, duplicate, delete', (tester) async {
    await controller.importPickedPaths(['/picked/first.mp4']);
    await pumpAt(
      tester,
      const Size(390, 844),
      EditorScreen(controller: controller),
    );
    controller.setPlayhead(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('split-button')));
    await tester.pumpAndSettle();
    expect(controller.videoTrack!.clips, hasLength(2));

    await tester.tap(find.byKey(const Key('duplicate-button')));
    await tester.pumpAndSettle();
    expect(controller.videoTrack!.clips, hasLength(3));

    await tester.tap(find.byKey(const Key('delete-button')));
    await tester.pumpAndSettle();
    expect(controller.videoTrack!.clips, hasLength(2));
    expect(tester.takeException(), isNull);
  });
}
