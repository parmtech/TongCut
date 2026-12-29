import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_dialog.dart';
import 'package:tongcut/editor/layer_animation.dart';
import 'package:tongcut/editor/text_decoration.dart';
import 'package:tongcut/editor/export_planner.dart' show coverPresetForCanvas;
import 'package:tongcut/editor/export_queue_panel.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/music_library.dart';
import 'package:tongcut/editor/sfx_library.dart';
import 'package:tongcut/editor/tool_sheets.dart';
import 'package:tongcut/editor/track_effects.dart';
import 'package:tongcut/editor/motion_tracking.dart';
import 'package:tongcut/home/draft_store.dart';
import 'package:tongcut/home/template_catalog.dart';
import 'package:tongcut/home/user_template.dart';
import 'package:tongcut/l10n/app_locale.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut/screens/home_screen.dart';
import 'package:tongcut/screens/photo_screen.dart';
import 'package:tongcut/screens/settings_screen.dart';
import 'package:tongcut/settings/app_settings.dart';
import 'package:tongcut/screens/templates_screen.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_motion/tongcut_motion.dart' as motion;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';
import 'package:tongcut_render/tongcut_render.dart';
import 'package:tongcut_text/tongcut_text.dart' as text;
import 'package:tongcut_track/tongcut_track.dart' as track;

/// Design screenshots rendered from the actual app code (M3).
///
/// Opt-in capture harness, not a golden comparison: it only runs when
/// TONGCUT_SCREENSHOT_DIR is set, so CI never compares pixels across
/// hosts/fonts. Run e.g.:
///
///   TONGCUT_SCREENSHOT_DIR=/tmp/tongcut-shots \
///     flutter test test/design_screenshots_test.dart
///
/// Honest scope: these are headless widget renders, not device
/// screenshots. The editor starts empty; tool/beauty sheets are opened
/// over a synthetic selected clip (labelled in the project name);
/// beauty preview is the panel's own labelled synthetic CPU reference;
/// templates are the real bundled K4 starter pack. The platform
/// default font is unavailable headless, so the harness loads the
/// app's declared fonts (FontManifest: MaterialIcons + bundled OFL
/// Noto/Bebas) and points the theme's text styles at bundled Noto
/// Sans for the render only — layout, colours, icons and copy are
/// the app's.
void main() {
  final outDir = Platform.environment['TONGCUT_SCREENSHOT_DIR'];
  final skip = outDir == null || outDir.isEmpty
      ? 'set TONGCUT_SCREENSHOT_DIR to capture design screenshots'
      : null;
  final t0 = DateTime.utc(2026, 12, 26, 9);
  const phone = Size(390, 844);
  const desktop = Size(1440, 900);

  late final List<assets.TemplateDef> starterTemplates;
  late final List<BundledMusicTrack> musicTracks;
  late final List<BundledSfx> sfxEffects;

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

    // Every font the app declares (MaterialIcons, Noto families,
    // Bebas, CupertinoIcons), exactly as a device would have them.
    final manifest =
        jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
    for (final entry in manifest.cast<Map<String, Object?>>()) {
      await load(entry['family']! as String, [
        for (final font
            in (entry['fonts']! as List).cast<Map<String, Object?>>())
          font['asset']! as String,
      ]);
    }
    // Default-family substitute (see header).
    await load('Roboto', [
      'assets/fonts/NotoSans-Regular.ttf',
      'assets/fonts/NotoSans-Bold.ttf',
    ]);
    await load('Noto Sans', [
      'assets/fonts/NotoSans-Regular.ttf',
      'assets/fonts/NotoSans-Bold.ttf',
    ]);
    await load('Noto Sans Gurmukhi', [
      'assets/fonts/NotoSansGurmukhi-Regular.ttf',
      'assets/fonts/NotoSansGurmukhi-Bold.ttf',
    ]);
    await load('Noto Sans Devanagari', [
      'assets/fonts/NotoSansDevanagari-Regular.ttf',
      'assets/fonts/NotoSansDevanagari-Bold.ttf',
    ]);
    await load('Bebas Neue', ['assets/fonts/BebasNeue-Regular.ttf']);
    if (outDir != null) Directory(outDir).createSync(recursive: true);
    // Load the real bundled starter pack once, here in real async:
    // rootBundle futures created inside one widget test's fake-async
    // zone can hang when reused by the next test.
    starterTemplates = await loadStarterTemplates();
    musicTracks = await loadBundledMusic();
    sfxEffects = await loadBundledSfx();
  });

  Future<void> capture(
    WidgetTester tester,
    String name,
    double pixelRatio,
  ) async {
    await tester.pumpAndSettle();
    // Let Image.memory previews (beauty synthetic face) decode.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const Key('screenshot-boundary')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: pixelRatio);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('$outDir/$name.png');
      await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
      // ignore: avoid_print
      print('screenshot ${file.path} ${image.width}x${image.height}');
      image.dispose();
    });
  }

  /// App theme with text styles pointed at bundled Noto Sans (see
  /// header); every other token/colour/shape is tongCutTheme()'s.
  ThemeData screenshotTheme([AppLocaleController? localeController]) {
    final family = localeController == null
        ? 'Noto Sans'
        : fontFamilyForLocale(localeController.locale);
    final base = tongCutTheme(
      fontFamily: family,
      fontFamilyFallback: localeController == null
          ? null
          : fontFallbackForLocale(localeController.locale),
    );
    return base.copyWith(
      textTheme: base.textTheme.apply(
        fontFamily: family,
        fontFamilyFallback: localeController == null
            ? null
            : fontFallbackForLocale(localeController.locale),
      ),
      primaryTextTheme: base.primaryTextTheme.apply(fontFamily: family),
      chipTheme: base.chipTheme.copyWith(
        labelStyle: base.chipTheme.labelStyle?.copyWith(
          fontFamily: family,
          fontFamilyFallback: localeController == null
              ? null
              : fontFallbackForLocale(localeController.locale),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: base.filledButtonTheme.style?.copyWith(
          textStyle: WidgetStatePropertyAll(
            TextStyle(fontFamily: family, fontWeight: FontWeight.w700),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          textStyle: TextStyle(fontFamily: family, fontWeight: FontWeight.w600),
        ),
      ),
      navigationBarTheme: base.navigationBarTheme.copyWith(
        labelTextStyle: WidgetStatePropertyAll(
          TextStyle(fontFamily: family, fontSize: 12),
        ),
      ),
      snackBarTheme: base.snackBarTheme.copyWith(
        contentTextStyle: base.snackBarTheme.contentTextStyle?.copyWith(
          fontFamily: family,
        ),
      ),
    );
  }

  Future<void> pump(
    WidgetTester tester,
    Size size,
    Widget home, {
    bool settle = true,
    AppLocaleController? localeController,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final app = MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: screenshotTheme(localeController),
      locale: localeController?.flutterLocale,
      supportedLocales: [
        for (final candidate in TongLocale.values) Locale(candidate.code),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: localeController == null
          ? null
          : (context, child) => DefaultTextStyle.merge(
              style: TextStyle(
                fontFamily: fontFamilyForLocale(localeController.locale),
                fontFamilyFallback: fontFallbackForLocale(
                  localeController.locale,
                ),
              ),
              child: child ?? const SizedBox.shrink(),
            ),
      home: home,
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: const Key('screenshot-boundary'),
        child: localeController == null
            ? app
            : TongCutLocaleScope(controller: localeController, child: app),
      ),
    );
    // Templates load via rootBundle (real async) behind an infinite
    // spinner, so pumpAndSettle can time out there; waitFor drives it.
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  /// Waits (real async) for rootBundle-backed content (templates).
  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 150 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  core.Project syntheticProject() => core.Project(
    id: 'design-screenshots',
    name: 'Sample project (synthetic clip)',
    canvas: core.CanvasSettings.vertical9x16(),
    fps: 30,
    timeline: core.Timeline(
      tracks: [
        core.Track(
          id: 'track-video',
          type: core.TrackType.video,
          name: 'Video',
          clips: [
            core.Clip(
              id: 'sample1',
              start: Duration.zero,
              duration: const Duration(seconds: 8),
              mediaId: 'sample-media',
              label: 'Sample clip',
            ),
          ],
        ),
        core.Track(id: 'track-text', type: core.TrackType.text, name: 'Text'),
        core.Track(
          id: 'track-audio',
          type: core.TrackType.audio,
          name: 'Audio',
        ),
      ],
    ),
    createdAt: t0,
    modifiedAt: t0,
  );

  Future<EditorController> pumpEditorWithClip(
    WidgetTester tester,
    Size size,
  ) async {
    final controller = EditorController(project: syntheticProject());
    addTearDown(controller.dispose);
    controller.selectClip('sample1');
    await pump(tester, size, EditorScreen(controller: controller));
    return controller;
  }

  Future<void> tapTool(WidgetTester tester, String label) async {
    // Phone: tools live in a lazily built horizontal strip, so
    // off-screen labels (Captions/Beauty/Canvas) do not exist until
    // scrolled to. Desktop: side-inspector list.
    final toolbar = find.byKey(const Key('bottom-toolbar'));
    if (toolbar.evaluate().isNotEmpty) {
      final finder = find.descendant(of: toolbar, matching: find.text(label));
      await tester.scrollUntilVisible(
        finder,
        80,
        scrollable: find.descendant(
          of: toolbar,
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(finder);
    } else {
      final finder = find.text(label).last;
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
    }
    await tester.pumpAndSettle();
  }

  for (final (name, size, ratio) in [
    ('phone', phone, 3.0),
    ('desktop', desktop, 1.5),
  ]) {
    testWidgets('home $name', (tester) async {
      // Empty draft store; the home screen prints this path, so keep
      // it stable and clearly a capture fixture, not a real library.
      final dir = Directory(
        '${Directory.systemTemp.path}/tongcut-design-drafts',
      );
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      dir.createSync(recursive: true);
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      await pump(
        tester,
        size,
        HomeScreen(
          store: DraftStore(dir, clock: () => t0),
          clock: () => t0,
        ),
      );
      expect(find.byKey(const Key('entry-new-project')), findsOneWidget);
      await capture(tester, 'tongcut-home-$name-from-code', ratio);
    }, skip: skip != null);

    testWidgets('editor (empty) $name', (tester) async {
      await pump(tester, size, const EditorScreen());
      expect(find.byKey(const Key('preview-stage')), findsOneWidget);
      await capture(tester, 'tongcut-editor-$name-from-code', ratio);
    }, skip: skip != null);

    testWidgets('templates $name', (tester) async {
      await pump(
        tester,
        size,
        TemplatesScreen(
          onUseTemplate: (_) {},
          loader: () async => starterTemplates,
        ),
        settle: false,
      );
      await waitFor(tester, find.text('Punjabi Wedding Reel'));
      expect(find.text('Punjabi Wedding Reel'), findsOneWidget);
      await capture(tester, 'tongcut-templates-$name-from-code', ratio);
      // Wedding category filter, same real screen/code.
      await tester.tap(find.byKey(const Key('templates-category-wedding')));
      await tester.pumpAndSettle();
      expect(find.text('Anand Karaj Film'), findsOneWidget);
      await capture(tester, 'tongcut-templates-wedding-$name-from-code', ratio);
    }, skip: skip != null);

    testWidgets('beauty $name', (tester) async {
      await pumpEditorWithClip(tester, size);
      await tapTool(tester, 'Beauty');
      expect(find.byKey(const Key('beauty-honest-note')), findsOneWidget);
      await capture(tester, 'tongcut-beauty-$name-from-code', ratio);
    }, skip: skip != null);
  }

  // Slice 8 desktop/tablet input: menu bar + media-bin panel +
  // inspector at desktop size, tabbed side panel at tablet size,
  // and the shortcuts help dialog. Headless renders from the
  // actual code over a synthetic selected clip — not device
  // screenshots, and no Pencil/OS-drag hardware is implied.
  testWidgets('desktop input editor desktop', (tester) async {
    await pumpEditorWithClip(tester, desktop);
    expect(find.byKey(const Key('editor-menu-bar')), findsOneWidget);
    expect(find.byKey(const Key('media-bin-panel')), findsOneWidget);
    expect(find.byKey(const Key('side-inspector')), findsOneWidget);
    await capture(tester, 'tongcut-desktop-input-desktop-from-code', 1.5);
  }, skip: skip != null);

  testWidgets('desktop input editor tablet', (tester) async {
    await pumpEditorWithClip(tester, const Size(834, 1112));
    expect(find.byKey(const Key('side-panel-tabs')), findsOneWidget);
    await tester.tap(find.text('Media'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('media-bin-panel')), findsOneWidget);
    await capture(tester, 'tongcut-desktop-input-tablet-from-code', 1.5);
  }, skip: skip != null);

  testWidgets('shortcuts help desktop', (tester) async {
    await pumpEditorWithClip(tester, desktop);
    await tester.tap(find.byKey(const Key('menu-view')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('menu-item-shortcutsHelp')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('shortcuts-help-dialog')), findsOneWidget);
    await capture(tester, 'tongcut-shortcuts-help-desktop-from-code', 1.5);
  }, skip: skip != null);

  // Every wired L1 tool sheet + Filters, phone size; Text also at
  // desktop size to show the sheet over the side-inspector layout.
  for (final label in [
    'Filters',
    'Audio',
    'Text',
    'Stickers',
    'Effects',
    'Captions',
  ]) {
    testWidgets('tool sheet $label phone', (tester) async {
      await pumpEditorWithClip(tester, phone);
      await tapTool(tester, label);
      if (label == 'Stickers') {
        // Own SVG shape stickers render in the sheet (real artwork,
        // loaded from the bundled pack); scroll them into view.
        await waitFor(tester, find.byKey(const Key('shape-sticker-heart')));
        await tester.scrollUntilVisible(
          find.byKey(const Key('shape-sticker-heart')),
          120,
          scrollable: find.byType(Scrollable).last,
        );
        // Live animated-sticker previews: fixed pump, no settle.
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const Key('svg-sticker-heart')), findsOneWidget);
      }
      if (label == 'Filters') {
        // Own asset-pack filters (24) below the grade controls.
        await waitFor(
          tester,
          find.byKey(const Key('pack-filter-punjabi-wedding-glow')),
        );
        await tester.scrollUntilVisible(
          find.byKey(const Key('pack-filter-punjabi-wedding-glow')),
          120,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
      }
      await capture(
        tester,
        'tongcut-tools-${label.toLowerCase()}-phone-from-code',
        3.0,
      );
    }, skip: skip != null);
  }

  // N4a colour grade tabs inside the Filters sheet, phone size.
  // The synthetic clip carries a real grade so sliders/HSL/curves/
  // LUT show applied state, not defaults.
  for (final tab in ['adjust', 'hsl', 'curves', 'wheels', 'lut']) {
    testWidgets('colour tab $tab phone', (tester) async {
      final controller = await pumpEditorWithClip(tester, phone);
      controller.setSelectedColourGrade(
        ColourGradeNode(
          adjustment: colour.ColourAdjustment(
            brightness: 15,
            contrast: 20,
            saturation: 25,
            temperature: 30,
            vignette: 40,
          ),
          hsl: colour.HslAdjustments({
            colour.HueBand.red: colour.HslBandAdjustment(saturation: 50),
          }),
          curves: colour.CurveSet(
            master: colour.ToneCurve([
              colour.CurvePoint(0, 0),
              colour.CurvePoint(0.25, 0.18),
              colour.CurvePoint(0.5, 0.58),
              colour.CurvePoint(0.75, 0.82),
              colour.CurvePoint(1, 1),
            ]),
          ),
          wheels: colour.ColourWheels(
            lift: colour.ColourWheel(x: -0.45, y: 0.25),
            gamma: colour.ColourWheel(x: 0.2, y: -0.1, luminance: 0.15),
            gain: colour.ColourWheel(x: 0.55, y: 0.1),
          ),
          lutName: 'Matte Lemon',
          lutPath: '/luts/lut-matte-lemon.cube',
          lutIntensity: 0.8,
        ),
      );
      await tapTool(tester, 'Filters');
      await tester.tap(find.byKey(Key('colour-tab-$tab')));
      await tester.pumpAndSettle();
      await capture(tester, 'tongcut-colour-$tab-phone-from-code', 3.0);
    }, skip: skip != null);
  }

  // Adjustment layers tab: a real layer clip over the synthetic
  // base, selected, with opacity/enabled controls showing.
  testWidgets('colour layers phone', (tester) async {
    final controller = await pumpEditorWithClip(tester, phone);
    controller.addAdjustmentLayerClip();
    controller.setSelectedAdjustmentLayer(opacity: 0.75);
    await tapTool(tester, 'Filters');
    await tester.tap(find.byKey(const Key('colour-tab-layers')));
    await tester.pumpAndSettle();
    await capture(tester, 'tongcut-colour-layers-phone-from-code', 3.0);
  }, skip: skip != null);

  // N4b motion tabs inside the Edit sheet, phone size. Two
  // synthetic clips with real keyframes / speed curve / transition
  // so graph, presets and readout show applied state.
  for (final tab in ['keyframes', 'speed', 'transitions']) {
    testWidgets('motion tab $tab phone', (tester) async {
      final project = core.Project(
        id: 'design-motion',
        name: 'Sample project (synthetic clips)',
        canvas: core.CanvasSettings.vertical9x16(),
        fps: 30,
        timeline: core.Timeline(
          tracks: [
            core.Track(
              id: 'track-video',
              type: core.TrackType.video,
              name: 'Video',
              clips: [
                core.Clip(
                  id: 'sample1',
                  start: Duration.zero,
                  duration: const Duration(seconds: 8),
                  mediaId: 'sample-media',
                  label: 'Sample clip',
                ),
                core.Clip(
                  id: 'sample2',
                  start: const Duration(seconds: 8),
                  duration: const Duration(seconds: 8),
                  mediaId: 'sample-media-2',
                  label: 'Second clip',
                ),
              ],
            ),
            core.Track(
              id: 'track-text',
              type: core.TrackType.text,
              name: 'Text',
            ),
            core.Track(
              id: 'track-audio',
              type: core.TrackType.audio,
              name: 'Audio',
            ),
          ],
        ),
        createdAt: t0,
        modifiedAt: t0,
      );
      final controller = EditorController(project: project);
      addTearDown(controller.dispose);
      controller.selectClip('sample1');
      controller.setPlayhead(Duration.zero);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.scale, 0.6);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.opacity, 0.4);
      // Slice 5 effect-parameter keyframes on the same clip.
      controller.upsertSelectedKeyframe(core.KeyframeProperty.blur, 0);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.brightness, -40);
      controller.upsertSelectedKeyframe(
        core.KeyframeProperty.effectOpacity,
        0.2,
      );
      controller.setPlayhead(const Duration(seconds: 4));
      controller.upsertSelectedKeyframe(core.KeyframeProperty.scale, 1.4);
      controller.setPlayhead(const Duration(seconds: 8));
      controller.upsertSelectedKeyframe(core.KeyframeProperty.scale, 1);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.opacity, 1);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.blur, 24);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.brightness, 40);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.effectOpacity, 1);
      controller.setPlayhead(const Duration(seconds: 4));
      controller.setSelectedSpeedCurve(
        motion.speedCurvePresetById('hero-middle').curve,
        presetId: 'hero-middle',
      );
      controller.setSelectedTransition(
        motion.transitionPresetById('tong-fade').instantiate(),
      );
      await pump(tester, phone, EditorScreen(controller: controller));
      await tapTool(tester, 'Edit');
      if (tab != 'keyframes') {
        await tester.tap(find.byKey(Key('motion-tab-$tab')));
        await tester.pumpAndSettle();
      }
      expect(find.byKey(const Key('motion-sheet')), findsOneWidget);
      await capture(tester, 'tongcut-motion-$tab-phone-from-code', 3.0);
      if (tab == 'keyframes') {
        // Effect-parameter keyframes: Blur property selected, its
        // animated track on the graph.
        await tester.ensureVisible(
          find.byKey(const Key('motion-property-blur')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('motion-property-blur')));
        await tester.pumpAndSettle();
        await capture(tester, 'tongcut-effect-keyframes-phone-from-code', 3.0);
      }
    }, skip: skip != null);
  }

  for (final (name, size, ratio) in [
    ('phone', phone, 3.0),
    ('desktop', desktop, 1.5),
  ]) {
    testWidgets('canvas sheet $name', (tester) async {
      final controller = await pumpEditorWithClip(tester, size);
      controller.updateCanvas(
        'Canvas depth (screenshot fixture)',
        (c) => c.copyWith(
          cropLeft: 0.1,
          cropRight: 0.1,
          flipHorizontal: true,
          backgroundKind: core.CanvasBackgroundKind.blur,
          frameStyle: core.CanvasFrameStyle.solid,
          frameWidthFraction: 0.02,
        ),
      );
      await tester.pumpAndSettle();
      await tapTool(tester, 'Canvas');
      expect(find.byKey(const Key('canvas-sheet')), findsOneWidget);
      await capture(tester, 'tongcut-canvas-$name-from-code', ratio);
    }, skip: skip != null);
  }

  testWidgets('tool sheet Text desktop', (tester) async {
    await pumpEditorWithClip(tester, desktop);
    await tapTool(tester, 'Text');
    await capture(tester, 'tongcut-tools-text-desktop-from-code', 1.5);
  }, skip: skip != null);

  // N4c captions: SRT-imported Gurmukhi cues + Matte Lemon Pop
  // style, sheet scrolled to the style sample / SRT sections.
  testWidgets('captions SRT + style phone', (tester) async {
    final controller = await pumpEditorWithClip(tester, phone);
    expect(
      controller.importSrt(
        '1\n00:00:00,500 --> 00:00:02,000\nਸਤਿ ਸ੍ਰੀ ਅਕਾਲ\n\n'
        '2\n00:00:02,500 --> 00:00:05,000\nਪੰਜਾਬੀ ਕੈਪਸ਼ਨ\n',
      ),
      2,
    );
    controller.applyCaptionStylePreset(
      text.captionPresetById('matte-lemon-pop')!,
    );
    await tapTool(tester, 'Captions');
    expect(find.byKey(const Key('captions-sheet')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('caption-style-sample')));
    await tester.pumpAndSettle();
    await capture(tester, 'tongcut-captions-srt-style-phone-from-code', 3.0);
  }, skip: skip != null);

  // Text animation + lyrics: editor preview at a playhead inside
  // the second manual caption (lyrics highlight + dimmed neighbours
  // over the synthetic clip, typewriter text mid-reveal), then the
  // Text sheet animation controls and Captions lyrics controls.
  // Headless render from actual code, not a device screenshot.
  testWidgets('text animation + lyrics phone', (tester) async {
    final controller = await pumpEditorWithClip(tester, phone);
    final textClip = controller.addTextClip(
      'HELLO TONGCUT',
      duration: const Duration(seconds: 6),
      animation: text.TextAnimationSet(
        animationIn: text.TextAnimation(
          type: text.TextAnimationType.typewriter,
          duration: const Duration(seconds: 2),
          easing: text.AnimationEasing.linear,
        ),
        loop: text.TextLoopAnimation.pulse,
      ),
    );
    expect(
      controller.importSrt(
        '1\n00:00:00,000 --> 00:00:02,000\nਪਹਿਲੀ ਲਾਈਨ\n\n'
        '2\n00:00:02,000 --> 00:00:04,000\nਦੂਜੀ ਲਾਈਨ ਗਾਓ\n\n'
        '3\n00:00:04,000 --> 00:00:06,000\nਤੀਜੀ ਲਾਈਨ\n',
      ),
      3,
    );
    controller.applyCaptionStylePreset(
      text.captionPresetById('matte-lemon-pop')!,
    );
    controller.applyLyricsSettings(text.LyricsSettings(enabled: true));
    controller.setPlayhead(const Duration(milliseconds: 3000));
    await tester.pumpAndSettle();
    expect(
      find.byKey(
        Key(
          'preview-lyrics-current-${controller.clipsOfType(core.TrackType.caption)[1].id}',
        ),
      ),
      findsOneWidget,
    );
    await capture(tester, 'tongcut-editor-lyrics-phone-from-code', 3.0);
    controller.selectClip(textClip!.id);
    await tester.pumpAndSettle();
    await tapTool(tester, 'Text');
    await tester.scrollUntilVisible(
      find.byKey(const Key('text-anim-preset-bounce-in')),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await capture(tester, 'tongcut-text-animation-phone-from-code', 3.0);
    Navigator.of(tester.element(find.byKey(const Key('text-sheet')))).pop();
    await tester.pumpAndSettle();
    await tapTool(tester, 'Captions');
    await tester.scrollUntilVisible(
      find.byKey(const Key('lyrics-enabled')),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await capture(tester, 'tongcut-captions-lyrics-phone-from-code', 3.0);
  }, skip: skip != null);

  // Text decoration + per-cue caption style (slice 6): Text sheet
  // stroke/shadow/glow/background controls on a decorated text
  // clip, then Captions sheet "This cue only" section on a
  // customized cue. Headless render from actual code, synthetic
  // clip labelled in the project name; not a device screenshot.
  testWidgets('text decoration + caption cue style phone', (tester) async {
    final controller = await pumpEditorWithClip(tester, phone);
    final textClip = controller.addTextClip(
      'ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ',
      duration: const Duration(seconds: 6),
      decoration: const TextDecoration(
        strokeEnabled: true,
        strokeWidthFraction: 0.006,
        shadowEnabled: true,
        glowEnabled: true,
        glowRadiusFraction: 0.02,
        backgroundEnabled: true,
        backgroundPaddingFraction: 0.015,
      ),
    );
    expect(
      controller.importSrt(
        '1\n00:00:00,000 --> 00:00:02,000\nਪਹਿਲੀ ਲਾਈਨ\n\n'
        '2\n00:00:02,000 --> 00:00:04,000\nਦੂਜੀ ਲਾਈਨ\n',
      ),
      2,
    );
    controller.applyCaptionStylePreset(
      text.captionPresetById('matte-lemon-pop')!,
    );
    final cue2 = controller.clipsOfType(core.TrackType.caption)[1];
    controller.applyCaptionCueStyle(cue2.id, {
      'fontSizeFraction': 0.08,
      'textColorArgb': 0xFF000000,
      'fontBold': true,
      'captionAlign': 'center',
      'captionPosition': 'top',
      ...const TextDecoration(
        glowEnabled: true,
        backgroundEnabled: true,
        backgroundColorArgb: 0xFFE8E277,
        backgroundPaddingFraction: 0.02,
      ).toProperties(),
    });
    controller.selectClip(textClip!.id);
    await tester.pumpAndSettle();
    await tapTool(tester, 'Text');
    await tester.scrollUntilVisible(
      find.byKey(const Key('text-glow-enabled')),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await capture(tester, 'tongcut-text-decoration-phone-from-code', 3.0);
    Navigator.of(tester.element(find.byKey(const Key('text-sheet')))).pop();
    await tester.pumpAndSettle();
    controller.selectClip(cue2.id);
    await tester.pumpAndSettle();
    await tapTool(tester, 'Captions');
    await tester.scrollUntilVisible(
      find.byKey(const Key('caption-cue-summary')),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await capture(tester, 'tongcut-caption-cue-style-phone-from-code', 3.0);
  }, skip: skip != null);

  // Template media slots + photo collage/background blur
  // (slice 7): Templates sheet over a real starter template with
  // its first slot filled through the fake-probe gateway, then
  // the photo editor with a real 2-photo collage. Headless
  // renders from actual code; not device screenshots.
  testWidgets('template slots + photo collage phone', (tester) async {
    final template = starterTemplates.first;
    final controller = EditorController(
      gateway: _ScreenshotGateway(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGN48aj8PwAIOANBjJBr7AAAAABJRU5ErkJggg==',
        ),
      ),
      project: projectFromTemplate(
        template,
        id: 'design-template-slots',
        now: t0,
      ),
    );
    addTearDown(controller.dispose);
    expect(controller.templateSlots, isNotEmpty);
    expect(
      await controller.importIntoTemplateSlot(
        controller.templateSlots.first.id,
        '/media/wedding-clip.mp4',
      ),
      isTrue,
    );
    await pump(tester, phone, EditorScreen(controller: controller));
    await tapTool(tester, 'Templates');
    await waitFor(tester, find.byKey(const Key('template-slot-summary')));
    expect(find.textContaining('slots filled'), findsWidgets);
    await capture(tester, 'tongcut-template-slots-phone-from-code', 3.0);
    Navigator.of(tester.element(find.byKey(const Key('template-slot-sheet'))))
        .pop();
    await tester.pumpAndSettle();

    // Photo collage + background blur from actual code: two real
    // generated PNGs (own synthetic colours, no external assets).
    final dir = Directory('${Directory.systemTemp.path}/tongcut-design-photo');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    Future<File> writePng(String name, ui.Color color) async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawRect(
        const ui.Rect.fromLTWH(0, 0, 160, 100),
        ui.Paint()..color = color,
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(160, 100);
      picture.dispose();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final file = File('${dir.path}/$name');
      await file.writeAsBytes(data!.buffer.asUint8List(), flush: true);
      return file;
    }

    late File red;
    late File blue;
    await tester.runAsync(() async {
      red = await writePng('red.png', const ui.Color(0xFFC62828));
      blue = await writePng('blue.png', const ui.Color(0xFF1565C0));
    });
    await pump(
      tester,
      phone,
      PhotoScreen(
        store: DraftStore(Directory('${dir.path}/drafts')),
        filterLoader: () async => const [],
      ),
    );
    await tester.enterText(find.byKey(const Key('photo-path-field')), red.path);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('photo-load-button')));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pumpAndSettle();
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
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('2 photos in a grid collage'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const Key('photo-preview')),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    // File-backed collage cells decode in real async; give them
    // cycles so the capture shows the photos, not empty cells.
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();
    }
    await capture(tester, 'tongcut-photo-collage-phone-from-code', 3.0);
  }, skip: skip != null);

  // Layer animation in/out/combo + video/body/photo effect
  // libraries: Effects sheet over a synthetic clip carrying a
  // pop-in/pulse animation and a stacked library effect.
  // Headless render from actual code, not a device screenshot.
  testWidgets('layer animation + effect library phone', (tester) async {
    final controller = await pumpEditorWithClip(tester, phone);
    controller.setSelectedLayerAnimation(
      const LayerAnimationSet(
        animationIn: LayerAnimIn.pop,
        animationOut: LayerAnimOut.fade,
        combo: LayerAnimCombo.pulse,
      ),
    );
    controller.setSelectedLibraryEffect('body-neon-outline', 0.8);
    controller.setSelectedLibraryEffect('video-rgb-split', 0.6);
    await tapTool(tester, 'Effects');
    await tester.scrollUntilVisible(
      find.byKey(const Key('layer-anim-status')),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('layer-anim-in-pop')), findsOneWidget);
    await capture(tester, 'tongcut-layer-animation-phone-from-code', 3.0);
    await tester.scrollUntilVisible(
      find.byKey(const Key('effect-library-category-body')),
      160,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await capture(tester, 'tongcut-effect-library-phone-from-code', 3.0);
  }, skip: skip != null);

  // N4c language: home + settings sheet in Punjabi (Gurmukhi),
  // rendered with the bundled Noto Sans Gurmukhi family.
  testWidgets('home + language sheet pa phone', (tester) async {
    final dir = Directory('${Directory.systemTemp.path}/tongcut-design-drafts');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final localeController = AppLocaleController(initial: TongLocale.pa);
    addTearDown(localeController.dispose);
    await pump(
      tester,
      phone,
      HomeScreen(
        store: DraftStore(dir, clock: () => t0),
        clock: () => t0,
      ),
      localeController: localeController,
    );
    expect(find.text('ਨਵਾਂ ਪ੍ਰੋਜੈਕਟ'), findsWidgets);
    await capture(tester, 'tongcut-home-pa-phone-from-code', 3.0);
    await tester.tap(find.byKey(const Key('home-settings')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settings-screen')), findsOneWidget);
    await capture(tester, 'tongcut-language-pa-phone-from-code', 3.0);
  }, skip: skip != null);

  // N4e audio depth inside the Audio sheet, phone size. The
  // synthetic clip carries real EQ/noise/voice/ducking state so
  // sliders and chips show applied values, not defaults. Headless
  // recorder is the honest unsupported stub, labelled in-sheet.
  testWidgets('audio depth phone', (tester) async {
    final controller = await pumpEditorWithClip(tester, phone);
    controller.setSelectedAudioFades(fadeInMs: 800, fadeOutMs: 1200);
    controller.setSelectedFadeCurve('qsin');
    controller.setSelectedEq(lowDb: 6, midDb: -3, highDb: 4);
    controller.setSelectedNoiseReduction(0.6);
    controller.setSelectedVoiceFx('echo');
    controller.setSelectedAudioRole('music');
    controller.setSelectedDucking(12);
    await tapTool(tester, 'Audio');
    expect(find.byKey(const Key('audio-voiceover-record')), findsOneWidget);
    await capture(tester, 'tongcut-audio-depth-phone-from-code', 3.0);
    await tester.scrollUntilVisible(
      find.byKey(const Key('audio-ducking')),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await capture(tester, 'tongcut-audio-eq-duck-phone-from-code', 3.0);
  }, skip: skip != null);

  // Audio-depth-2: loudness + extract inside the Audio sheet,
  // phone size. The synthetic clip carries a measured loudness
  // state (target + measured gain) so chips/status show applied
  // values, not defaults.
  testWidgets('audio waveform loudness phone', (tester) async {
    final controller = await pumpEditorWithClip(tester, phone);
    controller.setSelectedLoudnessTarget(-14);
    controller.updateClip(
      controller.selectedClipId!,
      properties: const {
        'loudnessMeasuredLufs': -23.5,
        'loudnessTruePeakDb': -8,
        'loudnessGainDb': 7,
      },
      commandLabel: 'Measure loudness',
      status: 'measured',
    );
    controller.setProjectLoudnessTarget(-16);
    await tapTool(tester, 'Audio');
    await tester.scrollUntilVisible(
      find.byKey(const Key('audio-loudness-measure')),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('audio-loudness-status')), findsOneWidget);
    await capture(
      tester,
      'tongcut-audio-waveform-loudness-phone-from-code',
      3.0,
    );
    await tester.scrollUntilVisible(
      find.byKey(const Key('audio-extract-track')),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await capture(tester, 'tongcut-audio-extract-phone-from-code', 3.0);
  }, skip: skip != null);

  // N4d track effects inside the Effects sheet, phone size: the
  // synthetic clip carries a real mask/chroma/stabilize set so
  // chips/sliders show applied state, not defaults.
  testWidgets('effects track phone', (tester) async {
    final controller = await pumpEditorWithClip(tester, phone);
    controller.setSelectedTrackEffects(
      ClipTrackEffects(
        mask: colour.CircleMask(radiusX: 0.35, radiusY: 0.35, feather: 0.08),
        chromaKey: defaultChromaKey(),
        stabilize: track.DeshakeSettings.strong,
        opticalFlow: true,
      ),
    );
    await tapTool(tester, 'Effects');
    expect(find.byKey(const Key('effects-sheet')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('fx-mask-circle')));
    await tester.pumpAndSettle();
    await capture(tester, 'tongcut-effects-track-phone-from-code', 3.0);
  }, skip: skip != null);

  // Slice 4: motion tracking + layer attach + custom-shape mask.
  // Synthetic project: polygon mask on the base clip (mask editor
  // canvas), then a text layer carrying a real stored track
  // (samples as the CV tracker emits) in the Effects sheet.
  // Headless render from actual code, not a device screenshot.
  testWidgets('motion tracking + mask editor phone', (tester) async {
    final controller = await pumpEditorWithClip(tester, phone);
    controller.setSelectedTrackEffects(
      ClipTrackEffects(mask: defaultMask('polygon')),
    );
    await tapTool(tester, 'Effects');
    expect(find.byKey(const Key('effects-sheet')), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const Key('fx-mask-edit-shape')),
      160,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('fx-mask-edit-shape')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mask-editor-canvas')), findsOneWidget);
    await capture(tester, 'tongcut-mask-editor-phone-from-code', 3.0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.close).last);
    await tester.pumpAndSettle();
    final textClip = controller.addTextClip(
      'Tracked label',
      duration: const Duration(seconds: 4),
    );
    expect(textClip, isNotNull);
    controller.setSelectedMotionAttach(
      MotionAttach(
        mode: MotionTrackMode.object,
        followScale: true,
        track: track.MotionTrack(
          samples: const [
            track.TrackSample(
              time: Duration.zero,
              position: track.Vec2(0.25, 0.5),
              confidence: 0.96,
            ),
            track.TrackSample(
              time: Duration(seconds: 2),
              position: track.Vec2(0.5, 0.45),
              scale: 1.15,
              confidence: 0.94,
            ),
            track.TrackSample(
              time: Duration(seconds: 4),
              position: track.Vec2(0.72, 0.42),
              scale: 1.3,
              confidence: 0.92,
            ),
          ],
        ),
      ),
    );
    await tapTool(tester, 'Effects');
    await tester.scrollUntilVisible(
      find.byKey(const Key('fx-track-run')),
      160,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Attached: object track'), findsOneWidget);
    await capture(tester, 'tongcut-motion-tracking-phone-from-code', 3.0);
  }, skip: skip != null);

  // Shader-preview parity slice: editor stage with a synthetic
  // green-screen frame (labelled sample clip) where the GPU
  // shader itself applies circle mask + chroma key + blur +
  // range blur — the preview frame is the shader output, not an
  // outline over the raw clip. Headless render, not a device
  // screenshot; device GPU execution NOT RUN.
  testWidgets('editor effects preview phone', (tester) async {
    final png = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 320, 240),
        Paint()..color = const Color(0xFF00C853),
      );
      canvas.drawRect(
        const Rect.fromLTWH(90, 50, 140, 140),
        Paint()..color = const Color(0xFFE8E277),
      );
      canvas.drawCircle(
        const Offset(160, 105),
        34,
        Paint()..color = const Color(0xFF8D5A3B),
      );
      canvas.drawRect(
        const Rect.fromLTWH(125, 140, 70, 50),
        Paint()..color = const Color(0xFF37474F),
      );
      final image = await recorder.endRecording().toImage(320, 240);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      return bytes!.buffer.asUint8List();
    });
    final controller = EditorController(gateway: _ScreenshotGateway(png!));
    addTearDown(controller.dispose);
    await tester.runAsync(() async {
      await controller.importFile('/synthetic/green-screen-sample.mp4');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    controller.setCanvasRatio(core.CanvasSettings.horizontal16x9());
    controller.selectClip(controller.videoTrack!.clips.first.id);
    controller.setSelectedEffectParams(blurSigma: 1.5);
    controller.setSelectedTrackEffects(
      ClipTrackEffects(
        mask: colour.CircleMask(radiusX: 0.42, radiusY: 0.42, feather: 0.06),
        chromaKey: colour.ChromaKey(
          keyColor: const colour.RgbColor(0, 200, 83),
          similarity: 0.15,
          blend: 0.1,
          spill: 0,
        ),
      ),
    );
    controller.addEffectClip(effect: 'blur', strength: 3);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await pump(tester, phone, EditorScreen(controller: controller));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pump();
    expect(find.byKey(const Key('preview-stage')), findsOneWidget);
    await capture(
      tester,
      'tongcut-editor-effects-preview-phone-from-code',
      3.0,
    );
  }, skip: skip != null);

  // Settings slice: real Settings screen from actual code, phone
  // + desktop, with a synthetic drafts/cache tree for storage.
  for (final (name, size, ratio) in [
    ('tongcut-settings-phone-from-code', phone, 3.0),
    ('tongcut-settings-desktop-from-code', desktop, 1.5),
  ]) {
    testWidgets('settings $name', (tester) async {
      final dir = Directory(
        '${Directory.systemTemp.path}/tongcut-design-settings',
      );
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      final drafts = Directory('${dir.path}/drafts')
        ..createSync(recursive: true);
      File('${drafts.path}/demo.tongcut')
          .writeAsBytesSync(List.filled(4096, 1));
      Directory('${dir.path}/cache').createSync();
      File('${dir.path}/cache/proxy.bin')
          .writeAsBytesSync(List.filled(2048, 1));
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final localeController = AppLocaleController();
      final settingsController = AppSettingsController(
        initial: const AppSettings(exportTier: ResolutionTier.p1080),
      );
      addTearDown(localeController.dispose);
      addTearDown(settingsController.dispose);
      await pump(
        tester,
        size,
        SettingsScreen(
          localeController: localeController,
          settingsController: settingsController,
          draftsRoot: drafts,
          systemTemp: Directory('${dir.path}/temp')..createSync(),
        ),
        localeController: localeController,
      );
      expect(find.byKey(const Key('settings-screen')), findsOneWidget);
      await capture(tester, name, ratio);
    }, skip: skip != null);
  }

  // Music browser + save-own-template slice: Audio sheet own-music
  // library (real bundled catalogue) and Templates screen with a
  // saved own template, from actual code.
  testWidgets('audio music browser phone', (tester) async {
    final controller = EditorController(project: syntheticProject());
    addTearDown(controller.dispose);
    controller.selectClip('sample1');
    await pump(
      tester,
      phone,
      Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            // Preloaded catalogue (real async, setUpAll) for the
            // rootBundle fake-async reason noted there; the sheet
            // and tracks are the real code/data.
            onPressed: () => showAudioSheet(
              context,
              controller,
              musicLoader: () async => musicTracks,
            ),
            child: const Text('open audio'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open audio'));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('River Calm'));
    expect(find.text('Own music library'), findsOneWidget);
    expect(find.text('Festival Pulse'), findsOneWidget);
    // Share/loop slice: auto-loop + beat-trim options on the sheet.
    expect(find.byKey(const Key('music-loop-toggle')), findsOneWidget);
    expect(find.byKey(const Key('music-beat-trim-toggle')), findsOneWidget);
    await capture(tester, 'tongcut-audio-music-phone-from-code', 3.0);
  }, skip: skip != null);

  // Share/loop slice: selected music clip loop/beat-trim controls.
  testWidgets('audio music loop controls phone', (tester) async {
    final base = syntheticProject();
    final project = base.copyWith(
      timeline: base.timeline.addClip(
        'track-audio',
        core.Clip(
          id: 'music1',
          start: Duration.zero,
          duration: const Duration(seconds: 4),
          mediaId: 'music-media',
          label: 'Festival Pulse',
          properties: const {
            'audioRole': 'music',
            'musicBpm': 124,
            'bundledMusicId': 'music-festival-pulse',
          },
        ),
      ),
    );
    final controller = EditorController(project: project);
    addTearDown(controller.dispose);
    controller.selectClip('music1');
    await pump(
      tester,
      phone,
      Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () => showAudioSheet(
              context,
              controller,
              musicLoader: () async => musicTracks,
            ),
            child: const Text('open audio'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open audio'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('audio-loop-to-end')),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('audio-loop-to-end')), findsOneWidget);
    expect(find.byKey(const Key('audio-beat-trim')), findsOneWidget);
    await capture(tester, 'tongcut-audio-music-loop-phone-from-code', 3.0);
  }, skip: skip != null);

  // Audio slice 3: own SFX library + beat markers in the Audio
  // sheet (real bundled catalogue, beat markers placed), from
  // actual code.
  testWidgets('audio sfx beats phone', (tester) async {
    final controller = EditorController(project: syntheticProject());
    addTearDown(controller.dispose);
    controller.selectClip('sample1');
    controller.setPlayhead(const Duration(milliseconds: 500));
    controller.addBeatMarkerAtPlayhead();
    controller.setPlayhead(const Duration(seconds: 1));
    controller.addBeatMarkerAtPlayhead();
    await pump(
      tester,
      phone,
      Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () => showAudioSheet(
              context,
              controller,
              musicLoader: () async => musicTracks,
              sfxLoader: () async => sfxEffects,
            ),
            child: const Text('open audio'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open audio'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('sfx-category-all')),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    expect(find.text('Own sound effects'), findsOneWidget);
    expect(find.text('Whoosh Up'), findsOneWidget);
    await capture(tester, 'tongcut-audio-sfx-phone-from-code', 3.0);
    await tester.scrollUntilVisible(
      find.byKey(const Key('audio-beat-detect')),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    expect(find.text('Beat markers'), findsOneWidget);
    expect(find.byKey(const Key('audio-beat-add')), findsOneWidget);
    await capture(tester, 'tongcut-audio-beats-phone-from-code', 3.0);
  }, skip: skip != null);

  for (final (name, size, ratio) in [
    ('phone', phone, 3.0),
    ('desktop', desktop, 1.5),
  ]) {
    testWidgets('your templates $name', (tester) async {
      final template = userTemplateFromProject(
        syntheticProject(),
        id: 'template-design',
        name: 'My Wedding Template',
        now: t0,
      );
      await pump(
        tester,
        size,
        TemplatesScreen(
          onUseTemplate: (_) {},
          loader: () async => starterTemplates,
          userTemplates: [template],
          onUseUserTemplate: (_) {},
          onExportUserTemplate: (_) async => '',
          onShareUserTemplate: (_) async => '',
          onDeleteUserTemplate: (_) {},
          onImportUserTemplate: (_) async => ('', [template]),
        ),
        settle: false,
      );
      await waitFor(tester, find.text('My Wedding Template'));
      expect(find.text('Your templates'), findsOneWidget);
      await capture(tester, 'tongcut-your-templates-$name-from-code', ratio);
    }, skip: skip != null);
  }
  testWidgets('editor timeline completeness phone', (tester) async {
    // Synthetic clips (labelled in the project name): one reversed,
    // one freeze frame, named markers — the timeline toolbar,
    // marker chips/ticks and clip badges render from real state.
    final project = core.Project(
      id: 'design-timeline',
      name: 'Sample project (synthetic clips)',
      canvas: core.CanvasSettings.vertical9x16(),
      fps: 30,
      timeline: core.Timeline(
        tracks: [
          core.Track(
            id: 'track-video',
            type: core.TrackType.video,
            name: 'Video',
            clips: [
              core.Clip(
                id: 'sample1',
                start: Duration.zero,
                duration: const Duration(seconds: 4),
                mediaId: 'sample-media',
                label: 'Opening',
                reversed: true,
              ),
              core.Clip(
                id: 'sample2',
                start: const Duration(seconds: 4),
                duration: const Duration(seconds: 3),
                mediaId: 'sample-media',
                label: 'Held frame',
                sourceIn: const Duration(seconds: 2),
                freezeFrame: true,
              ),
              core.Clip(
                id: 'sample3',
                start: const Duration(seconds: 7),
                duration: const Duration(seconds: 4),
                mediaId: 'sample-media',
                label: 'Closing',
              ),
            ],
          ),
          core.Track(
            id: 'track-audio',
            type: core.TrackType.audio,
            name: 'Audio',
          ),
        ],
        markers: [
          core.TimelineMarker(
            id: 'mk-hook',
            time: const Duration(seconds: 2),
            label: 'Hook',
          ),
          core.TimelineMarker(
            id: 'mk-drop',
            time: const Duration(seconds: 7),
            label: 'Drop',
          ),
        ],
      ),
      createdAt: t0,
      modifiedAt: t0,
    );
    final controller = EditorController(project: project);
    addTearDown(controller.dispose);
    controller.selectClip('sample1');
    controller.setPlayhead(const Duration(seconds: 2));
    await pump(tester, phone, EditorScreen(controller: controller));
    expect(find.byKey(const Key('timeline-actions')), findsOneWidget);
    expect(find.byKey(const Key('marker-mk-hook')), findsOneWidget);
    await capture(tester, 'tongcut-editor-timeline-phone-from-code', 3.0);
    // Clip sheet over the same editor: duplicate/ripple/reverse/
    // freeze, replace media, markers.
    await tester.scrollUntilVisible(
      find.byKey(const Key('clip-actions-button')),
      80,
      scrollable: find.descendant(
        of: find.byKey(const Key('timeline-actions')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('clip-actions-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('clip-sheet')), findsOneWidget);
    await capture(tester, 'tongcut-clip-sheet-phone-from-code', 3.0);
  }, skip: skip != null);
  testWidgets('export sheet batch + cover phone', (tester) async {
    final controller = await pumpEditorWithClip(tester, phone);
    await tester.tap(find.byKey(const Key('export-button')));
    await tester.pumpAndSettle();
    expect(find.byType(ExportDialog), findsOneWidget);
    await capture(tester, 'tongcut-export-sheet-phone-from-code', 3.0);
    // Scroll the sheet to the batch + cover sections.
    await tester.ensureVisible(find.byKey(const Key('export-cover-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('Batch export'), findsOneWidget);
    expect(find.text('Cover / thumbnail'), findsOneWidget);
    await capture(tester, 'tongcut-export-batch-cover-phone-from-code', 3.0);
    expect(controller.exportQueue.jobs, isEmpty);
  }, skip: skip != null);

  testWidgets('export queue panel phone', (tester) async {
    final controller = EditorController(project: syntheticProject());
    addTearDown(controller.dispose);
    // Synthetic queued jobs (labelled sample project; no encode
    // runs in the capture — jobs are enqueued directly).
    controller.exportQueue.enqueue(
      ExportJob(
        id: 'shot-1',
        preset: controller.presetForExport(tier: ResolutionTier.p1080),
        inputPath: 'sample-media',
        finalOutputPath: '/Movies/TongCut/sample-1080p.mp4',
      ),
    );
    controller.exportQueue.enqueue(
      ExportJob(
        id: 'shot-2',
        preset: controller.presetForExport(tier: ResolutionTier.p720),
        inputPath: 'sample-media',
        finalOutputPath: '/Movies/TongCut/sample-720p.mp4',
      ),
    );
    controller.exportQueue.enqueue(
      ExportJob(
        id: 'shot-3',
        preset: coverPresetForCanvas(controller.project.canvas),
        inputPath: 'sample-media',
        finalOutputPath: '/Pictures/TongCut/sample-cover.png',
      ),
    );
    controller.exportQueue.startNext();
    controller.exportQueue.updateProgress('shot-1', 0.42);
    controller.exportQueue.pause('shot-3');
    await pump(
      tester,
      phone,
      Scaffold(body: ExportQueuePanel(controller: controller)),
    );
    expect(find.text('Export queue'), findsOneWidget);
    await capture(tester, 'tongcut-export-queue-phone-from-code', 3.0);
  }, skip: skip != null);
}

/// Fake gateway for the effects-preview capture: probe + still
/// frame are synthetic (labelled sample clip in the UI).
class _ScreenshotGateway extends MediaGateway {
  _ScreenshotGateway(this.framePng);

  final Uint8List framePng;

  @override
  String? get exportVideoEncoder => null;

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
  }) async => framePng;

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
    source: 'screenshot fake probe',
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
