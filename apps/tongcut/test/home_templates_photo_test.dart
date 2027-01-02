import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/home/draft_store.dart';
import 'package:tongcut/home/template_catalog.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut/screens/home_screen.dart';
import 'package:tongcut/screens/photo_screen.dart';
import 'package:tongcut/screens/templates_screen.dart';

/// 1x1 transparent PNG.
const _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAADCAYAAAC09K7GAAAAFUlEQVR4nGN88aj8PwMSYGJAAxgCAJ5/A0bLJD9sAAAAAElFTkSuQmCC';

void main() {
  late Directory tempDir;
  late DraftStore store;
  final t0 = DateTime.utc(2026, 12, 26, 9);

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tongcut-l2-ui');
    store = DraftStore(tempDir, clock: () => t0);
  });

  tearDown(() async {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> pumpHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: HomeScreen(store: store, clock: () => t0),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Waits (real async) until [finder] matches — for rootBundle /
  /// image-decode futures that fake-async pumpAndSettle cannot drive.
  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  group('own asset pack catalog', () {
    test('bundled copies are byte-identical to canonical pack', () {
      // flutter test runs with cwd = apps/tongcut.
      for (final id in kStarterTemplateIds) {
        final bundled = File(templateAssetPath(id)).readAsBytesSync();
        final canonical = File('../../assets/starter/templates/$id.json')
            .readAsBytesSync();
        expect(bundled, canonical, reason: 'template $id drifted');
      }
      for (final id in kStarterFilterIds) {
        final bundled = File(filterAssetPath(id)).readAsBytesSync();
        final canonical = File('../../assets/starter/filters/$id.json')
            .readAsBytesSync();
        expect(bundled, canonical, reason: 'filter $id drifted');
      }
    });

    test(
      'all 168 templates + 160 filters load via rootBundle and parse',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final templates = await loadStarterTemplates();
        // Slice D: manifest-driven loaders; starter IDs are the
        // display-order prefix, depth assets follow.
        expect(templates, hasLength(168));
        expect(
          templates.map((t) => t.id).take(kStarterTemplateIds.length),
          kStarterTemplateIds,
        );
        final filters = await loadStarterFilters();
        expect(filters, hasLength(160));
        expect(
          filters.map((f) => f.id).take(kStarterFilterIds.length),
          kStarterFilterIds,
        );
        final filterIds = filters.map((f) => f.id).toSet();
        for (final template in templates) {
          expect(template.slots, isNotEmpty, reason: template.id);
          expect(template.totalDurationSeconds, greaterThan(0));
          expect(
            filterIds,
            contains(template.filterId),
            reason: '${template.id} filter must be in the pack',
          );
        }
      },
    );

    test('template instantiates a saveable placeholder-slot project', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final templates = await loadStarterTemplates();
      final reel = templates.firstWhere((t) => t.id == 'reel-quick-9x16');
      final project = projectFromTemplate(reel, id: 'project-t', now: t0);
      expect(project.name, 'Quick Reel project');
      expect(project.canvas.width, 1080);
      expect(project.canvas.height, 1920);
      expect(project.duration.inMilliseconds, 8500);
      final video = project.timeline.tracks.first;
      expect(video.clips, hasLength(4));
      for (final clip in video.clips) {
        expect(clip.mediaId, isNull);
        expect(clip.properties['templatePlaceholder'], isTrue);
        expect(clip.properties['filterId'], 'vivid-pop');
      }
      expect(project.missingMediaIds, isEmpty);
      // Round-trips through the draft store / .tongcut format.
      store.saveProject(project);
      expect(store.loadProject('project-t'), project);
    });
  });

  group('home drafts UI', () {
    testWidgets('empty state is honest, no placeholder drafts', (tester) async {
      await pumpHome(tester);
      await tester.scrollUntilVisible(
        find.byKey(const Key('drafts-empty')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('drafts-empty')), findsOneWidget);
      expect(find.textContaining('Placeholder draft'), findsNothing);
      expect(find.text('0 saved'), findsOneWidget);
    });

    testWidgets('saved draft shows, opens in editor, back saves', (
      tester,
    ) async {
      store.saveProject(
        newEmptyProject(id: 'project-1', now: t0, name: 'My Reel'),
      );
      await pumpHome(tester);
      await tester.scrollUntilVisible(
        find.byKey(const Key('draft-project-1')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('My Reel'), findsOneWidget);
      expect(find.text('1 saved'), findsOneWidget);

      await tester.tap(find.byKey(const Key('draft-project-1')));
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
      expect(find.text('My Reel'), findsOneWidget);

      await tester.tap(find.byTooltip('Back to home'));
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsNothing);
      expect(find.byKey(const Key('home-notice')), findsOneWidget);
      expect(store.loadProject('project-1').name, 'My Reel');
    });

    testWidgets('new project creates a real draft file', (tester) async {
      await pumpHome(tester);
      await tester.tap(find.byKey(const Key('entry-new-project')));
      await tester.pumpAndSettle();
      // Slice 19: picker first; draft already saved before it.
      expect(find.byKey(const Key('media-picker')), findsOneWidget);
      expect(store.list().drafts, hasLength(1));
      await tester.tap(find.byKey(const Key('picker-back')));
      await tester.pumpAndSettle();
      expect(store.list().drafts.single.project.name, 'Untitled project');
      expect(store.list().recovery, isEmpty);
    });

    testWidgets('recovery banner restores autosave into editor', (
      tester,
    ) async {
      store.saveProject(
        newEmptyProject(id: 'project-1', now: t0, name: 'Saved name'),
      );
      store.writeAutosave(
        newEmptyProject(id: 'project-1', now: t0, name: 'Recovered name'),
        revision: 5,
        now: t0.add(const Duration(minutes: 10)),
      );
      await pumpHome(tester);
      expect(find.byKey(const Key('recovery-project-1')), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const Key('recovery-restore-project-1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('recovery-restore-project-1')));
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
      expect(find.text('Recovered name'), findsOneWidget);
      await tester.tap(find.byTooltip('Back to home'));
      await tester.pumpAndSettle();
      expect(store.loadProject('project-1').name, 'Recovered name');
      expect(store.list().recovery, isEmpty);
    });

    testWidgets('corrupt draft file is surfaced with delete', (tester) async {
      File('${tempDir.path}/broken.tongcut').writeAsStringSync('junk');
      await pumpHome(tester);
      await tester.scrollUntilVisible(
        find.byKey(const Key('corrupt-broken.tongcut')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('Unreadable: broken.tongcut'), findsOneWidget);
      await tester.tap(find.byKey(const Key('corrupt-delete-broken.tongcut')));
      await tester.pumpAndSettle();
      expect(File('${tempDir.path}/broken.tongcut').existsSync(), isFalse);
    });
  });

  group('templates UI', () {
    testWidgets('templates entry lists own pack; use creates draft+editor', (
      tester,
    ) async {
      await pumpHome(tester);
      await tester.tap(find.byKey(const Key('entry-templates')));
      await waitFor(tester, find.byKey(const Key('templates-grid')));
      expect(find.byType(TemplatesScreen), findsOneWidget);
      // Slice D virtualised grid: search narrows to the card.
      await tester.enterText(
        find.byKey(const Key('templates-search')),
        'punjabi wedding reel',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('template-punjabi-wedding-reel-9x16')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('template-business-promo-9x16')),
        findsNothing,
      );

      await tester.tap(
        find.byKey(const Key('use-template-punjabi-wedding-reel-9x16')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
      expect(find.text('Punjabi Wedding Reel project'), findsOneWidget);
      final drafts = store.list().drafts;
      expect(drafts, hasLength(1));
      expect(drafts.single.project.duration.inMilliseconds, 14500);

      await tester.tap(find.byTooltip('Back to home'));
      await tester.pumpAndSettle();
      expect(find.byType(HomeScreen), findsOneWidget);
    });
  });

  group('photo UI', () {
    testWidgets('photo entry opens model-wired screen; load+crop+save', (
      tester,
    ) async {
      final imageFile = File('${tempDir.path}/pic.png')
        ..writeAsBytesSync(base64Decode(_pngBase64));
      await pumpHome(tester);
      await tester.tap(find.byKey(const Key('entry-photo')));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoScreen), findsOneWidget);
      expect(find.textContaining('No photo loaded yet'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('photo-path-field')),
        imageFile.path,
      );
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('photo-load-button')));
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
      await waitFor(tester, find.byKey(const Key('photo-preview')));
      expect(find.byKey(const Key('photo-preview')), findsOneWidget);
      expect(find.textContaining('Loaded 4×3'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.byKey(const Key('photo-aspect-square')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const Key('photo-aspect-square')));
      await tester.pumpAndSettle();
      expect(find.textContaining('aspect square'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.byKey(const Key('photo-filter-matte-lemon')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(
        find.byKey(const Key('photo-filter-matte-lemon')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('photo-filter-matte-lemon')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('photo-filter-strength')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('photo-filter-strength')), findsOneWidget);

      // Slice B: photo effects library in photo mode.
      await tester.scrollUntilVisible(
        find.byKey(const Key('photo-effect-photo-sepia')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const Key('photo-effect-photo-sepia')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('photo-effect-strength-photo-sepia')),
        findsOneWidget,
      );

      await tester.scrollUntilVisible(
        find.byKey(const Key('photo-save-session')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -300));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('photo-save-session')));
      await tester.pumpAndSettle();
      expect(store.listPhotoSessions(), ['photo-pic']);
      final saved = store.loadPhotoSession('photo-pic');
      expect(saved.filter?.filterId, 'matte-lemon');
      expect(saved.effects.map((e) => e.effectId), ['photo-sepia']);
      expect(saved.aspect.name, 'square');
    });

    testWidgets('missing image file fails honestly', (tester) async {
      tester.view.physicalSize = const Size(390, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: PhotoScreen(store: store),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('photo-path-field')),
        '${tempDir.path}/nope.jpg',
      );
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('photo-load-button')));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not read image'), findsOneWidget);
      expect(find.byKey(const Key('photo-preview')), findsNothing);
    });
  });
}
