import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/beauty/beauty_panel.dart';
import 'package:tongcut/beauty/beauty_preview.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut_beauty/tongcut_beauty.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// K3 beauty UI wiring: panel sliders/presets/before-after drive the
/// deterministic CPU-reference pipeline on the synthetic fixture,
/// settings save per clip (undoable, project-format round-trip), and
/// export warns honestly when beauty was not pre-rendered
/// (slice 18). No real face/device claim in this file.
core.Project _project({Map<String, Object?> clipProperties = const {}}) {
  final now = DateTime.utc(2026);
  return core.Project(
    id: 'k3',
    name: 'K3 beauty',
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
              properties: clipProperties,
            ),
          ],
        ),
      ],
    ),
    createdAt: now,
    modifiedAt: now,
  );
}

media.ProbedMediaAsset _asset() => media.FfprobeParser.parseAsset(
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
  id: 'base',
  uri: '/media/base.mp4',
  importedAt: DateTime.utc(2026),
);

void main() {
  group('CPU-reference preview renderer (synthetic fixture)', () {
    final renderer = BeautyPreviewRenderer(size: 96);

    test('identity settings render the original bytes exactly', () {
      final edited = renderer.renderEdited(BeautySettings.identity);
      expect(beautyMeanAbsDiff(renderer.originalImage, edited), 0);
      expect(edited.pixels, renderer.originalImage.pixels);
    });

    test('skin + lipstick + portrait light change pixels, alpha kept', () {
      final settings = BeautySettings(
        strengths: const {
          BeautyParameter.skinSmooth: 80,
          BeautyParameter.lipstick: 80,
          BeautyParameter.faceSlim: 60,
          BeautyParameter.portraitLight: 60,
        },
        colours: {BeautyColourSlot.lipstick: RgbaColor.fromHex('#B03060')},
      );
      final edited = renderer.renderEdited(settings);
      expect(beautyMeanAbsDiff(renderer.originalImage, edited), greaterThan(0));
      for (var i = 3; i < edited.pixels.length; i += 4) {
        expect(edited.pixels[i], renderer.originalImage.pixels[i]);
      }
      final plan = renderer.planFor(settings);
      expect(plan.faceUsable, isTrue);
      expect(plan.passes, isNotEmpty);
      expect(plan.notes, isEmpty);
    });

    test('every preset renders and plans without notes on fixture', () {
      for (final preset in beautyPresets) {
        final edited = renderer.renderEdited(preset.settings);
        expect(edited.pixels.length, 96 * 96 * 4, reason: preset.id);
        expect(
          renderer.planFor(preset.settings).notes,
          isEmpty,
          reason: preset.id,
        );
      }
    });
  });

  group('controller per-clip beauty storage', () {
    test('save, round-trip, undo, clear', () {
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      controller.selectClip('base1');
      expect(controller.selectedBeauty.isIdentity, isTrue);

      final settings = BeautySettings(
        strengths: const {BeautyParameter.skinSmooth: 45},
        colours: {BeautyColourSlot.blush: RgbaColor.fromHex('#E8A08A')},
      );
      controller.setSelectedBeauty(settings);
      expect(controller.selectedBeauty, settings);
      expect(
        controller.status,
        contains('Applied on-device in preview and export'),
      );
      // Stored JSON-safe in clip properties (project format bag).
      final raw = controller.selectedClip!.properties['beauty'];
      expect(raw, isA<Map<String, Object?>>());
      expect(BeautySettings.fromJson(raw! as Map<String, Object?>), settings);

      controller.undo();
      expect(controller.selectedBeauty.isIdentity, isTrue);
      controller.redo();
      expect(controller.selectedBeauty, settings);

      controller.setSelectedBeauty(BeautySettings.identity);
      expect(controller.selectedClip!.properties['beauty'], isNull);
    });

    test('unreadable stored beauty fails closed to identity', () {
      final controller = EditorController(
        project: _project(
          clipProperties: const {
            'beauty': {
              'strengths': {'skinSmooth': 999},
            },
          },
        ),
      );
      addTearDown(controller.dispose);
      controller.selectClip('base1');
      expect(controller.selectedBeauty.isIdentity, isTrue);
    });

    test('no selected clip: honest status, no crash', () {
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      controller.setSelectedBeauty(
        BeautySettings(strengths: const {BeautyParameter.skinSmooth: 10}),
      );
      expect(controller.status, contains('Select a clip'));
    });
  });

  test('export planner warns beauty is saved but not applied', () {
    final settings = BeautySettings(
      strengths: const {BeautyParameter.skinSmooth: 45},
    );
    final plan = planExport(
      project: _project(clipProperties: {'beauty': settings.toJson()}),
      bin: {'base': _asset()},
      preset: ExportPreset(
        id: 'k3-test',
        label: '320x240',
        size: PlatformSize.landscape169,
        fps: 30,
        widthOverride: 320,
        heightOverride: 240,
      ),
      tempOutputPath: '/tmp/k3.mp4.part',
    );
    expect(
      plan.warnings.join(' '),
      contains('not applied in export (face detection unavailable'),
    );
    // And no beauty filter sneaks into the graph.
    final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
    expect(graph, isNot(contains('beauty')));
  });

  group('beauty panel widget', () {
    Future<EditorController> pumpEditor(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      controller.selectClip('base1');
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: EditorScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      return controller;
    }

    testWidgets('Beauty tool opens panel with honest synthetic note', (
      tester,
    ) async {
      await pumpEditor(tester);
      await tester.tap(find.text('Beauty'));
      await tester.pumpAndSettle();
      expect(find.byType(BeautyPanel), findsOneWidget);
      expect(find.byKey(const Key('beauty-honest-note')), findsOneWidget);
      expect(find.textContaining('synthetic face'), findsWidgets);
      expect(find.byKey(const Key('beauty-preview')), findsOneWidget);
      expect(find.byKey(const Key('beauty-slider-skinSmooth')), findsOneWidget);
    });

    testWidgets('preset + slider commit to the clip; reset clears', (
      tester,
    ) async {
      final controller = await pumpEditor(tester);
      await tester.tap(find.text('Beauty'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('beauty-preset-bare-glow')));
      await tester.pumpAndSettle();
      expect(
        controller.selectedBeauty.strengthOf(BeautyParameter.skinSmooth),
        35,
      );
      expect(find.byKey(const Key('beauty-plan')), findsOneWidget);

      await tester.drag(
        find.byKey(const Key('beauty-slider-skinSmooth')),
        const Offset(120, 0),
      );
      await tester.pumpAndSettle();
      expect(
        controller.selectedBeauty.strengthOf(BeautyParameter.skinSmooth),
        greaterThan(35),
      );

      await tester.tap(find.byKey(const Key('beauty-reset')));
      await tester.pumpAndSettle();
      expect(controller.selectedBeauty.isIdentity, isTrue);
    });

    testWidgets('before/after: split toggle and hold-original', (tester) async {
      await pumpEditor(tester);
      await tester.tap(find.text('Beauty'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('beauty-preset-studio-portrait')),
      );
      await tester.tap(find.byKey(const Key('beauty-preset-studio-portrait')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('beauty-preview-edited')), findsOneWidget);
      expect(find.byKey(const Key('beauty-preview-original')), findsNothing);

      await tester.tap(find.byKey(const Key('beauty-split-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('beauty-preview-original')), findsOneWidget);
      expect(find.byKey(const Key('beauty-split-slider')), findsOneWidget);
      await tester.drag(
        find.byKey(const Key('beauty-split-slider')),
        const Offset(-60, 0),
      );
      await tester.pumpAndSettle();

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('beauty-hold-original'))),
      );
      await tester.pump();
      expect(find.byKey(const Key('beauty-preview-edited')), findsNothing);
      expect(find.byKey(const Key('beauty-preview-original')), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('beauty-preview-edited')), findsOneWidget);
    });

    testWidgets('makeup category shows sliders and colour swatches', (
      tester,
    ) async {
      final controller = await pumpEditor(tester);
      await tester.tap(find.text('Beauty'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('beauty-category-makeup')),
      );
      await tester.tap(find.byKey(const Key('beauty-category-makeup')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('beauty-slider-lipstick')), findsOneWidget);
      final swatch = find.byKey(const Key('beauty-swatch-lipstick-#B03060'));
      await tester.scrollUntilVisible(
        swatch,
        80,
        scrollable: find.descendant(
          of: find.byKey(const Key('beauty-controls-list')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.ensureVisible(swatch);
      await tester.pumpAndSettle();
      await tester.tap(swatch);
      await tester.pumpAndSettle();
      expect(
        controller.selectedBeauty.colourOf(BeautyColourSlot.lipstick)?.hex,
        '#B03060',
      );
    });

    testWidgets('no clip selected: Beauty tool says select a clip', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: EditorScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Beauty'));
      await tester.pump();
      expect(find.text('Select a clip, then apply beauty'), findsOneWidget);
      expect(find.byType(BeautyPanel), findsNothing);
    });
  });
}
