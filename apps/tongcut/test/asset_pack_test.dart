import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/colour_grade.dart';
import 'package:tongcut/editor/colour_sheet.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/motion_edit.dart';
import 'package:tongcut/editor/motion_sheet.dart';
import 'package:tongcut/editor/tool_sheets.dart';
import 'package:tongcut/home/template_catalog.dart';
import 'package:tongcut/screens/templates_screen.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';

/// Own asset pack (pack 1.7.0, 1014 assets incl. 72 own SFX + 20 own animated stickers): bundled copies
/// drift-checked against the canonical pack + licence manifest,
/// every catalogue loads/parses, cross-references resolve, and the
/// new templates/filters/transitions/word stickers/text styles are
/// applied through the real editor UI state (undoable), not just
/// listed. Device rendering/export of the new presets: NOT RUN here
/// (host widget/controller evidence only).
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

core.Project _project() {
  final now = DateTime.utc(2026, 12, 27);
  return core.Project(
    id: 'asset-pack',
    name: 'Asset pack',
    canvas: core.CanvasSettings.vertical9x16(),
    fps: 30,
    timeline: core.Timeline(
      tracks: [
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          name: 'Video',
          clips: [
            core.Clip(
              id: 'clip1',
              start: Duration.zero,
              duration: const Duration(seconds: 4),
              mediaId: 'm1',
              label: 'First',
            ),
            core.Clip(
              id: 'clip2',
              start: const Duration(seconds: 4),
              duration: const Duration(seconds: 4),
              mediaId: 'm2',
              label: 'Second',
            ),
          ],
        ),
        core.Track(id: 't', type: core.TrackType.text, name: 'Text'),
        core.Track(id: 'a', type: core.TrackType.audio, name: 'Audio'),
      ],
    ),
    createdAt: now,
    modifiedAt: now,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pack drift + manifest', () {
    test('bundled copies byte-identical to canonical pack', () {
      // flutter test runs with cwd = apps/tongcut.
      final manifest = assets.AssetPackManifest.parse(
        File('../../assets/starter/manifest.json').readAsStringSync(),
      );
      expect(manifest.version, '1.7.0');
      expect(manifest.assets, hasLength(1014));
      expect(manifest.validate(), isEmpty);
      // Licence records deduplicated: 8 complete shared records,
      // every asset resolves one by licenceRef (slice J size fix;
      // inline encoding was 1,107,130 bytes per copy).
      expect(manifest.licenceRecords, hasLength(8));
      expect(
        manifest.assets.every(
          (a) =>
              a.licenceRef != null &&
              a.licenceRecord == manifest.licenceRecords[a.licenceRef!],
        ),
        isTrue,
      );
      expect(
        File(starterManifestAssetPath).readAsBytesSync(),
        File('../../assets/starter/manifest.json').readAsBytesSync(),
        reason: 'bundled manifest drifted',
      );
      expect(
        File('../../assets/starter/manifest.json').lengthSync(),
        lessThan(400000),
        reason: 'canonical manifest over the 400KB size target',
      );
      expect(
        File(starterManifestAssetPath).lengthSync(),
        lessThan(400000),
        reason: 'bundled manifest over the 400KB size target',
      );
      var bundled = 0;
      for (final asset in manifest.assets) {
        final copy = File('assets/starter/${asset.file}');
        expect(copy.existsSync(), isTrue, reason: '${asset.file} not bundled');
        expect(
          copy.readAsBytesSync(),
          File('../../assets/starter/${asset.file}').readAsBytesSync(),
          reason: '${asset.file} drifted',
        );
        bundled++;
      }
      // All 1014 bundled, including the 144 own music loops
      // (48 WAV + 96 parameterised definitions), the 72 own
      // sound effects and the 20 own animated stickers
      // (byte-identical + licence-checked above).
      expect(bundled, 1014);
      expect(
        Directory('assets/starter/sfx').listSync().whereType<File>().length,
        72,
      );
      expect(
        Directory('assets/starter/music').listSync().whereType<File>().length,
        144,
      );
      // No unrecorded bundled files in the pack directories.
      final recorded = {
        for (final a in manifest.assets) a.file,
        'manifest.json',
      };
      for (final sub in [
        'templates',
        'filters',
        'transitions',
        'text-styles',
        'stickers',
        'luts',
        'music',
        'sfx',
      ]) {
        for (final entity in Directory('assets/starter/$sub').listSync()) {
          if (entity is File) {
            final rel = '$sub/${entity.uri.pathSegments.last}';
            expect(recorded, contains(rel), reason: 'unrecorded $rel');
          }
        }
      }
    });

    test('catalogues load, parse and cross-reference', () async {
      final templates = await loadStarterTemplates();
      final filters = await loadStarterFilters();
      final transitions = await loadStarterTransitions();
      final words = await loadStarterWordStickers();
      final styles = await loadStarterTextStyles();
      final manifest = await loadStarterManifest();
      // Manifest-driven loaders (slice D): display-order prefix
      // lists first, then the rest of the pack; counts are the
      // full pack, not the prefix lists.
      expect(
        templates.map((t) => t.id).take(kStarterTemplateIds.length),
        kStarterTemplateIds,
      );
      expect(
        filters.map((f) => f.id).take(kStarterFilterIds.length),
        kStarterFilterIds,
      );
      expect(
        transitions.map((t) => t.id).take(kStarterTransitionIds.length),
        kStarterTransitionIds,
      );
      expect(
        words.map((w) => w.id).take(kStarterWordStickerIds.length),
        kStarterWordStickerIds,
      );
      expect(
        styles.map((s) => s.id).take(kStarterTextStyleIds.length),
        kStarterTextStyleIds,
      );
      expect(await loadStarterStickerShapeIds(), hasLength(108));
      expect(manifest.assets, hasLength(1014));
      expect(
        manifest.ofKind(assets.AssetKind.textStyle),
        hasLength(styles.length),
      );

      final filterIds = filters.map((f) => f.id).toSet();
      final transitionIds = transitions.map((t) => t.id).toSet();
      final styleIds = styles.map((s) => s.id).toSet();
      for (final template in templates) {
        expect(filterIds, contains(template.filterId), reason: template.id);
        for (final slot in template.slots) {
          expect(
            transitionIds,
            contains(slot.transitionIn),
            reason: '${template.id} slot ${slot.index}',
          );
        }
        if (template.textStyleId.isNotEmpty) {
          expect(styleIds, contains(template.textStyleId), reason: template.id);
        }
      }
      // Expansion coverage: wedding/Punjabi/business/reel plus the
      // slice-16 worldwide categories.
      final categories = templates.map((t) => t.category).toSet();
      expect(
        categories,
        containsAll([
          'wedding',
          'punjabi',
          'business',
          'reel',
          'starter',
          'travel',
          'sport',
          'food',
          'education',
          'music',
          'nature',
          'family',
          'fashion',
          'technology',
          'celebration',
          'portrait',
          'kids',
          'pets',
          'automotive',
          'home',
          'health',
          'news',
        ]),
      );
      expect(templates, hasLength(168));
      expect(filters, hasLength(160));
      expect(transitions, hasLength(190));
      expect(words, hasLength(48));
      expect(styles, hasLength(84));
      expect(words.where((w) => w.category == 'punjabi'), hasLength(11));
      expect(
        words.firstWhere((w) => w.id == 'sat-sri-akal').fontId,
        'noto-sans-gurmukhi',
      );
      for (final transition in transitions) {
        expect(
          transition.ffmpegFilter(offsetSeconds: 1),
          startsWith('xfade=transition=${transition.xfade}:'),
          reason: transition.id,
        );
      }
    });

    test(
      'wedding template instantiates with style + filter recorded',
      () async {
        final templates = await loadStarterTemplates();
        final wedding = templates.firstWhere(
          (t) => t.id == 'punjabi-wedding-reel-9x16',
        );
        final project = projectFromTemplate(
          wedding,
          id: 'wedding-1',
          now: DateTime.utc(2026, 12, 27),
        );
        expect(project.canvas.width, 1080);
        expect(project.canvas.height, 1920);
        expect(project.duration.inMilliseconds, 14500);
        final video = project.timeline.tracks.first;
        expect(video.clips, hasLength(5));
        expect(
          video.clips.first.properties['filterId'],
          'punjabi-wedding-glow',
        );
        expect(video.clips.first.properties['transitionIn'], 'dip-white');
        final text = project.timeline.tracks[1];
        expect(text.clips.first.properties['textStyleId'], 'wedding-names');
      },
    );
  });

  group('apply paths (controller state)', () {
    late EditorController controller;
    setUp(() {
      controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      controller.selectClip('clip1');
    });
    tearDown(() => controller.dispose());

    test('pack filter maps to grade and records packFilterId', () async {
      final filters = await loadStarterFilters();
      final preset = filters.firstWhere((f) => f.id == 'haldi-yellow');
      final grade = gradeForPackFilter(preset);
      expect(grade.adjustment.saturation, closeTo(22, 0.001));
      expect(grade.adjustment.temperature, greaterThan(0));
      controller.setSelectedColourGrade(grade, packFilterId: preset.id);
      expect(
        controller.selectedClip!.properties['packFilterId'],
        'haldi-yellow',
      );
      expect(controller.selectedColourGrade.isIdentity, isFalse);
      controller.undo();
      expect(controller.selectedClip!.properties['packFilterId'], isNull);
      controller.redo();
      // A manual grade edit clears the pack id (grade diverged).
      controller.setSelectedColourGrade(grade);
      expect(controller.selectedClip!.properties['packFilterId'], isNull);
    });

    test('pack transition places exact xfade primitive', () async {
      final transitions = await loadStarterTransitions();
      final preset = transitions.firstWhere((t) => t.id == 'circle-open');
      final instance = packTransitionInstance(preset);
      expect(instance.xfadeName, 'circleopen');
      expect(instance.presetId, 'pack-circle-open');
      controller.setSelectedTransition(instance);
      expect(controller.selectedTransition?.xfadeName, 'circleopen');
      expect(controller.selectedTransition?.presetId, 'pack-circle-open');
      controller.undo();
      expect(controller.selectedTransition, isNull);
    });

    test('word sticker + text style ids round-trip on clips', () async {
      final words = await loadStarterWordStickers();
      final sticker = words.firstWhere((w) => w.id == 'mubarak');
      final clip = controller.addStickerClip(
        stickerId: 'pack-${sticker.id}',
        content: sticker.content,
        fontId: sticker.fontId,
      );
      expect(clip.text, 'ਮੁਬਾਰਕ');
      expect(clip.properties['fontId'], 'noto-sans-gurmukhi');
      final styles = await loadStarterTextStyles();
      final style = styles.firstWhere((s) => s.id == 'punjabi-title');
      final text = controller.addTextClip(
        'ਪੰਜਾਬੀ',
        fontId: style.fontId,
        bold: style.bold,
        box: style.box,
        fontSizeFraction: style.sizeFraction,
        textX: style.x,
        textY: style.y,
        colorArgb: style.colorArgb,
        textStyleId: style.id,
      );
      expect(text!.properties['textStyleId'], 'punjabi-title');
      expect(text.properties['textColorArgb'], 0xFFE8E277);
    });
  });

  group('pack UI wiring', () {
    Future<void> waitFor(WidgetTester tester, Finder finder) async {
      for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
      }
      await tester.pump();
    }

    Future<EditorController> pumpSheet(
      WidgetTester tester,
      Widget Function(EditorController) sheet,
    ) async {
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      addTearDown(controller.dispose);
      controller.selectClip('clip1');
      tester.view.physicalSize = const Size(390, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: Scaffold(body: sheet(controller)),
        ),
      );
      await tester.pump();
      return controller;
    }

    testWidgets('templates screen filters by wedding category', (tester) async {
      final templates = await tester.runAsync(loadStarterTemplates);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: TemplatesScreen(
            onUseTemplate: (_) {},
            loader: () async => templates!,
          ),
        ),
      );
      await waitFor(tester, find.byKey(const Key('templates-grid')));
      // Slice D: virtualised grid + search header — scroll the
      // card into view instead of assuming it is built.
      await tester.scrollUntilVisible(
        find.text('Punjabi Wedding Reel'),
        600,
        maxScrolls: 100,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('templates-scroll')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Punjabi Wedding Reel'), findsOneWidget);
      // Back to the top so the category chips are built again.
      final scrollable = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byKey(const Key('templates-scroll')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      scrollable.position.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('templates-category-business')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('templates-category-business')));
      await tester.pumpAndSettle();
      expect(find.text('Business Promo'), findsOneWidget);
      expect(find.text('Punjabi Wedding Reel'), findsNothing);
    });

    testWidgets('colour sheet applies a pack filter', (tester) async {
      final controller = await pumpSheet(
        tester,
        (c) => ColourSheet(controller: c),
      );
      await waitFor(tester, find.byKey(const Key('pack-filter-haldi-yellow')));
      await tester.ensureVisible(
        find.byKey(const Key('pack-filter-haldi-yellow')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pack-filter-haldi-yellow')));
      await tester.pump();
      expect(
        controller.selectedClip!.properties['packFilterId'],
        'haldi-yellow',
      );
      expect(controller.selectedColourGrade.isIdentity, isFalse);
    });

    testWidgets('motion sheet applies a pack transition', (tester) async {
      final controller = await pumpSheet(
        tester,
        (c) => MotionSheet(controller: c),
      );
      await tester.tap(find.byKey(const Key('motion-tab-transitions')));
      await tester.pump();
      await waitFor(
        tester,
        find.byKey(const Key('pack-transition-circle-open')),
      );
      await tester.ensureVisible(
        find.byKey(const Key('pack-transition-circle-open')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pack-transition-circle-open')));
      await tester.pump();
      expect(controller.selectedTransition?.presetId, 'pack-circle-open');
      expect(controller.selectedTransition?.xfadeName, 'circleopen');
    });

    testWidgets('text sheet applies a pack text style', (tester) async {
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      addTearDown(controller.dispose);
      tester.view.physicalSize = const Size(390, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () => showTextSheet(context, controller),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await waitFor(tester, find.byKey(const Key('text-style-punjabi-title')));
      await tester.enterText(find.byKey(const Key('text-field')), 'ਪੰਜਾਬੀ');
      // Unfocus first: pumpAndSettle never settles while the text
      // field cursor blinks, and timed pumps missed the chip tap.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('text-style-punjabi-title')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('text-style-punjabi-title')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('text-add')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('text-add')));
      await tester.pumpAndSettle();
      final clips = controller.clipsOfType(core.TrackType.text);
      expect(clips, hasLength(1));
      expect(clips.single.properties['textStyleId'], 'punjabi-title');
      expect(clips.single.properties['fontId'], 'noto-sans-gurmukhi');
    });

    testWidgets('stickers sheet adds a Punjabi word sticker', (tester) async {
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      addTearDown(controller.dispose);
      tester.view.physicalSize = const Size(390, 1600);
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
      await tester.pump();
      await waitFor(tester, find.byKey(const Key('pack-sticker-mubarak')));
      // Live animated-sticker previews never settle: scroll with
      // fixed pumps (ensureVisible would pumpAndSettle).
      await tester.scrollUntilVisible(
        find.byKey(const Key('pack-sticker-mubarak')),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const Key('pack-sticker-mubarak')));
      await tester.pumpAndSettle();
      final clips = controller.clipsOfType(core.TrackType.sticker);
      expect(clips, hasLength(1));
      expect(clips.single.text, 'ਮੁਬਾਰਕ');
      expect(clips.single.properties['stickerId'], 'pack-mubarak');
    });
  });
}
