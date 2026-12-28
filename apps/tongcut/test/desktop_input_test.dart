import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart'
    show PointerDownEvent, PointerHoverEvent, PointerMoveEvent, PointerUpEvent;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/desktop_input.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut/timeline/timeline_widget.dart';
import 'package:tongcut_export/tongcut_export.dart';

/// Slice 8 desktop/tablet input: shortcuts, drag-drop, menus,
/// inspector/media-bin panels, stylus pointer handling. Only
/// FFmpeg process execution is faked; every action drives the
/// real controller/timeline. Hardware Pencil/stylus and real OS
/// drag-drop are NOT RUN (device layer) — synthetic pointer/key
/// events only, labelled as such.
class _FakeGateway extends MediaGateway {
  @override
  String? get exportVideoEncoder => null;

  static final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGN48aj8PwAIOANBjJBr7AAAAABJRU5ErkJggg==',
  );

  @override
  Future<String> probeJson(String path) async {
    if (path.contains('broken')) {
      throw MediaGatewayException('ffprobe: no such file');
    }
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

Future<EditorController> _pumpEditor(
  WidgetTester tester,
  Size size, {
  bool? useNativeMenuBar,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final controller = EditorController(gateway: _FakeGateway());
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: tongCutTheme(),
      home: EditorScreen(
        controller: controller,
        useNativeMenuBar: useNativeMenuBar,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

Future<void> _key(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool control = false,
  bool shift = false,
}) async {
  if (control) {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  }
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

void main() {
  group('shortcut catalogue', () {
    test('every action has a binding and a display form', () {
      expect(editorShortcuts, hasLength(EditorActionId.values.length));
      for (final shortcut in editorShortcuts) {
        expect(shortcut.activators, isNotEmpty, reason: shortcut.label);
        expect(shortcut.display, isNotEmpty, reason: shortcut.label);
      }
      // Ctrl and Cmd variants both bound for modifier shortcuts.
      final undo = shortcutFor(EditorActionId.undo).activators
          .whereType<SingleActivator>();
      expect(undo.any((a) => a.control), isTrue);
      expect(undo.any((a) => a.meta), isTrue);
    });
  });

  group('dropped-path payload validation', () {
    test('keeps real paths, dedupes, refuses junk and over-cap', () {
      final parsed = FileDropBridge.parseDroppedPaths({
        'paths': ['/a/clip.mp4', '/a/clip.mp4', '', 42, ' /b/song.mp3 '],
        'nativeRefused': 2,
      });
      expect(parsed.paths, ['/a/clip.mp4', '/b/song.mp3']);
      expect(parsed.refusedOverCap, 2);

      final many = FileDropBridge.parseDroppedPaths({
        'paths': [for (var i = 0; i < 70; i++) '/f/$i.mp4'],
      });
      expect(many.paths, hasLength(FileDropBridge.maxFilesPerDrop));
      expect(many.refusedOverCap, 70 - FileDropBridge.maxFilesPerDrop);

      expect(FileDropBridge.parseDroppedPaths('junk').paths, isEmpty);
      expect(FileDropBridge.parseDroppedPaths(null).paths, isEmpty);
    });

    test('uri-list parses file URIs, refuses others', () {
      final paths = FileDropBridge.parseUriList(
        '# comment\r\n'
        'file:///home/you/My%20Clip.mp4\r\n'
        'https://example.com/x.mp4\r\n'
        'file://otherhost/share.mp4\r\n'
        'file:///tmp/a.mp3\n',
      );
      expect(paths, ['/home/you/My Clip.mp4', '/tmp/a.mp3']);
    });
  });

  group('controller drop + navigation actions', () {
    test('importDroppedFiles imports good, refuses broken by count', () async {
      final controller = EditorController(gateway: _FakeGateway());
      addTearDown(controller.dispose);
      final result = await controller.importDroppedFiles([
        '/media/a.mp4',
        '/media/broken.mp4',
        '/media/b.mp3',
      ], refusedOverCap: 1);
      expect(result.imported, 2);
      expect(result.refused, 2);
      expect(controller.mediaBin, hasLength(2));
      expect(controller.status, contains('2 imported'));
      expect(controller.status, contains('2 refused'));
    });

    test(
      'addBinAssetAt places, refuses overlap/wrong lane, undoable',
      () async {
        final controller = EditorController(gateway: _FakeGateway());
        addTearDown(controller.dispose);
        await controller.importFile('/media/a.mp4'); // clip 0-6s video
        final mediaId = controller.mediaBin.single.id;

        // Occupied span refused, project untouched.
        final clipsBefore = controller.videoTrack!.clips.length;
        expect(
          controller.addBinAssetAt(
            mediaId,
            at: const Duration(seconds: 2),
            trackId: 'track-video',
          ),
          isFalse,
        );
        expect(controller.videoTrack!.clips, hasLength(clipsBefore));
        expect(controller.status, contains('does not fit'));

        // Wrong lane kind refused.
        expect(
          controller.addBinAssetAt(
            mediaId,
            at: const Duration(seconds: 20),
            trackId: 'track-audio',
          ),
          isFalse,
        );
        expect(controller.status, contains('belongs on a video track'));

        // Free span placed + selected + undoable.
        expect(
          controller.addBinAssetAt(
            mediaId,
            at: const Duration(seconds: 10),
            trackId: 'track-video',
          ),
          isTrue,
        );
        expect(controller.selectedClip!.start, const Duration(seconds: 10));
        controller.undo();
        expect(controller.videoTrack!.clips, hasLength(clipsBefore));
      },
    );

    test('split/seek/marker/clip navigation', () async {
      final controller = EditorController(gateway: _FakeGateway());
      addTearDown(controller.dispose);
      await controller.importFile('/media/a.mp4');
      controller.setPlayhead(const Duration(seconds: 2));
      expect(controller.splitSelectedAtPlayhead(), isTrue);
      expect(controller.videoTrack!.clips, hasLength(2));

      controller.seekBy(const Duration(seconds: 5));
      // Clamped to the 6s timeline end.
      expect(controller.playhead, const Duration(seconds: 6));
      controller.seekBy(-controller.frameStep);
      expect(controller.playhead.inMilliseconds, closeTo(5967, 2));

      controller.setPlayhead(const Duration(seconds: 1));
      controller.addMarkerAtPlayhead(label: 'Intro');
      controller.setPlayhead(Duration.zero);
      expect(controller.jumpMarker(next: true)!.label, 'Intro');
      expect(controller.playhead, const Duration(seconds: 1));

      final first = controller.selectAdjacentClip(next: false);
      expect(first!.start, Duration.zero);
    });
  });

  group('editor shortcuts drive real actions (desktop)', () {
    testWidgets('space/split/undo/redo/delete/zoom/help', (tester) async {
      final controller = await _pumpEditor(tester, const Size(1440, 900));
      await controller.importFile('/media/a.mp4');
      await tester.pumpAndSettle();
      controller.setPlayhead(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      // Split with S.
      await _key(tester, LogicalKeyboardKey.keyS);
      expect(controller.videoTrack!.clips, hasLength(2));

      // Undo / redo with Ctrl+Z / Ctrl+Shift+Z.
      await _key(tester, LogicalKeyboardKey.keyZ, control: true);
      expect(controller.videoTrack!.clips, hasLength(1));
      await _key(tester, LogicalKeyboardKey.keyZ, control: true, shift: true);
      expect(controller.videoTrack!.clips, hasLength(2));

      // Play/pause with Space.
      await _key(tester, LogicalKeyboardKey.space);
      expect(controller.playing, isTrue);
      await _key(tester, LogicalKeyboardKey.space);
      expect(controller.playing, isFalse);

      // Seek with L/J and arrows.
      controller.setPlayhead(Duration.zero);
      await _key(tester, LogicalKeyboardKey.keyL);
      expect(controller.playhead, const Duration(seconds: 5));
      await _key(tester, LogicalKeyboardKey.arrowLeft);
      expect(controller.playhead.inMilliseconds, closeTo(4967, 2));

      // Marker with M, jump with [ ].
      await _key(tester, LogicalKeyboardKey.keyM);
      expect(controller.timeline.markers, hasLength(1));
      controller.setPlayhead(Duration.zero);
      await _key(tester, LogicalKeyboardKey.bracketRight);
      expect(controller.playhead, controller.timeline.markers.single.time);

      // Zoom with + then Ctrl+0 reset (slider label follows).
      await _key(tester, LogicalKeyboardKey.equal);
      expect(
        tester.widget<Text>(find.byKey(const Key('zoom-label'))).data,
        '35 px/s',
      );
      await _key(tester, LogicalKeyboardKey.digit0, control: true);
      expect(
        tester.widget<Text>(find.byKey(const Key('zoom-label'))).data,
        '28 px/s',
      );

      // Duplicate Ctrl+D, delete Delete. (Undo pruned the split
      // selection; arrow-down reselects via shortcut.)
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(controller.selectedClip, isNotNull);
      final before = controller.videoTrack!.clips.length;
      await _key(tester, LogicalKeyboardKey.keyD, control: true);
      expect(controller.videoTrack!.clips.length, before + 1, reason: controller.status);
      await _key(tester, LogicalKeyboardKey.delete);
      expect(controller.videoTrack!.clips.length, before);

      // Help with ?.
      await _key(tester, LogicalKeyboardKey.slash, shift: true);
      expect(find.byKey(const Key('shortcuts-help-dialog')), findsOneWidget);
      expect(find.byKey(const Key('shortcut-undo')), findsOneWidget);
      await tester.tap(find.byKey(const Key('shortcuts-help-close')));
      await tester.pumpAndSettle();
    });

    testWidgets('Ctrl+O opens import, Ctrl+E opens export', (tester) async {
      await _pumpEditor(tester, const Size(1440, 900));
      await _key(tester, LogicalKeyboardKey.keyO, control: true);
      expect(find.byKey(const Key('import-path-field')), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await _key(tester, LogicalKeyboardKey.keyE, control: true);
      expect(find.textContaining('Export'), findsWidgets);
    });
  });

  group('menus', () {
    testWidgets('in-app menu bar items invoke editor actions', (tester) async {
      final controller = await _pumpEditor(tester, const Size(1440, 900));
      await controller.importFile('/media/a.mp4');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('editor-menu-bar')), findsOneWidget);

      await tester.tap(find.byKey(const Key('menu-edit')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('menu-item-duplicate')));
      await tester.pumpAndSettle();
      expect(controller.videoTrack!.clips, hasLength(2));

      await tester.tap(find.byKey(const Key('menu-view')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('menu-item-zoomIn')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const Key('zoom-label'))).data,
        '35 px/s',
      );
    });

    testWidgets('native menu bar wraps editor when forced (macOS path)', (
      tester,
    ) async {
      await _pumpEditor(tester, const Size(1440, 900), useNativeMenuBar: true);
      expect(find.byType(PlatformMenuBar), findsOneWidget);
      // No duplicate in-app menu bar on the native path.
      expect(find.byKey(const Key('editor-menu-bar')), findsNothing);
    });
  });

  group('panels', () {
    testWidgets('desktop: bin panel + inspector sliders/actions', (
      tester,
    ) async {
      final controller = await _pumpEditor(tester, const Size(1440, 900));
      expect(find.byKey(const Key('media-bin-panel')), findsOneWidget);
      expect(find.byKey(const Key('bin-panel-empty')), findsOneWidget);
      await controller.importFile('/media/a.mp4');
      await tester.pumpAndSettle();
      final mediaId = controller.mediaBin.single.id;
      expect(find.byKey(Key('bin-panel-$mediaId')), findsOneWidget);
      expect(find.byKey(const Key('side-inspector')), findsOneWidget);

      // Inspector volume slider commits one undoable edit.
      final slider = find.byKey(const Key('inspector-volume'));
      await tester.ensureVisible(slider);
      await tester.drag(slider, const Offset(60, 0));
      await tester.pumpAndSettle();
      expect(controller.canUndo, isTrue);
      expect(controller.status, contains('Volume'));

      // Inspector duplicate button.
      final dup = find.byKey(const Key('inspector-duplicate'));
      await tester.ensureVisible(dup);
      await tester.tap(dup);
      await tester.pumpAndSettle();
      expect(controller.videoTrack!.clips, hasLength(2));
    });

    testWidgets('tablet: tabbed side panel tools/media/inspect', (
      tester,
    ) async {
      final controller = await _pumpEditor(tester, const Size(834, 1112));
      expect(find.byKey(const Key('side-panel-tabs')), findsOneWidget);
      expect(find.byKey(const Key('side-panel-tools')), findsOneWidget);
      await controller.importFile('/media/a.mp4');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Media'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('media-bin-panel')), findsOneWidget);

      await tester.tap(find.text('Inspect'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('side-panel-inspector')), findsOneWidget);
      expect(find.byKey(const Key('inspector-volume')), findsOneWidget);
    });

    testWidgets('bin item drags onto timeline lane at drop point', (
      tester,
    ) async {
      final controller = await _pumpEditor(tester, const Size(1440, 900));
      await controller.importFile('/media/a.mp4'); // 0-6s on video
      await tester.pumpAndSettle();
      final mediaId = controller.mediaBin.single.id;

      final binItem = find.byKey(Key('bin-panel-$mediaId'));
      final target = find.byKey(const Key('timeline-drop-target'));
      final targetRect = tester.getRect(target);
      // Drop well right of the existing clip, on the video lane
      // (first lane under the ruler).
      final dropPoint = Offset(targetRect.left + 210, targetRect.top + 24 + 22);
      final gesture = await tester.startGesture(tester.getCenter(binItem));
      await tester.pump(const Duration(milliseconds: 700)); // long press
      await gesture.moveTo(dropPoint);
      await tester.pump();
      expect(find.byKey(const Key('timeline-drop-highlight')), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(controller.videoTrack!.clips, hasLength(2));
      expect(
        controller.videoTrack!.clips.last.start,
        greaterThan(const Duration(seconds: 6)),
      );
    });
  });

  group('stylus pointer handling (synthetic events)', () {
    test('pressure classification + fine scale + barrel button', () {
      const light = PointerDownEvent(
        kind: PointerDeviceKind.stylus,
        pressure: 0.1,
        pressureMin: 0,
        pressureMax: 1,
      );
      final info = StylusPointerInfo.fromEvent(light);
      expect(info.isStylus, isTrue);
      expect(info.fineMode, isTrue);
      expect(info.dragScale, 0.25);

      const firm = PointerDownEvent(
        kind: PointerDeviceKind.stylus,
        pressure: 0.9,
        pressureMin: 0,
        pressureMax: 1,
        buttons: 2,
      );
      final firmInfo = StylusPointerInfo.fromEvent(firm);
      expect(firmInfo.fineMode, isFalse);
      expect(firmInfo.dragScale, 1.0);
      expect(firmInfo.barrelButtonDown, isTrue);
    });

    testWidgets('hover shows line; light-pressure trim is fine; '
        'palm touch rejected while stylus down', (tester) async {
      final controller = await _pumpEditor(tester, const Size(1440, 900));
      await controller.importFile('/media/a.mp4');
      await tester.pumpAndSettle();
      final clip = controller.videoTrack!.clips.single;
      final clipFinder = find.byKey(Key('clip-${clip.id}'));
      final clipRect = tester.getRect(clipFinder);

      // Stylus hover over the clip: hover line + time appear.
      await tester.sendEventToBinding(
        PointerHoverEvent(
          kind: PointerDeviceKind.stylus,
          position: clipRect.center,
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('hover-line')), findsOneWidget);
      expect(find.byKey(const Key('hover-time')), findsOneWidget);

      // Light-pressure stylus drag right by 56px at 28px/s would
      // move 2s at 1:1; fine mode moves a quarter of that (~0.5s),
      // but the clip starts at 0 with no neighbour, so it moves.
      final start = clipRect.center;
      await tester.sendEventToBinding(
        PointerDownEvent(
          pointer: 7,
          kind: PointerDeviceKind.stylus,
          position: start,
          pressure: 0.1,
          pressureMin: 0,
          pressureMax: 1,
        ),
      );
      await tester.pump();
      // Palm: a touch pointer landing while the stylus is down
      // must not start its own drag/selection change.
      await tester.sendEventToBinding(
        PointerDownEvent(
          pointer: 8,
          kind: PointerDeviceKind.touch,
          position: start + const Offset(10, 0),
        ),
      );
      await tester.sendEventToBinding(
        PointerMoveEvent(
          pointer: 7,
          kind: PointerDeviceKind.stylus,
          position: start + const Offset(56, 0),
          pressure: 0.1,
          pressureMin: 0,
          pressureMax: 1,
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendEventToBinding(
        PointerUpEvent(
          pointer: 7,
          kind: PointerDeviceKind.stylus,
          position: start + const Offset(56, 0),
        ),
      );
      await tester.sendEventToBinding(
        const PointerUpEvent(pointer: 8, kind: PointerDeviceKind.touch),
      );
      await tester.pumpAndSettle();
      final moved = controller.videoTrack!.clips.single;
      expect(moved.start.inMilliseconds, inInclusiveRange(400, 600));
    });
  });

  testWidgets('timeline widget alone: drop target disabled without callback', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: TimelineWidget())),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('timeline-drop-target')), findsOneWidget);
    expect(find.byKey(const Key('timeline-drop-highlight')), findsNothing);
  });
}
