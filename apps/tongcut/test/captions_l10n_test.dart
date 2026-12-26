import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/caption_io.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/home/draft_store.dart';
import 'package:tongcut/l10n/app_locale.dart';
import 'package:tongcut/main.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut/screens/home_screen.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_text/tongcut_text.dart' as text;

/// N4c: SRT import/export + caption style presets wired into the
/// app (tongcut_text was model-only), and the EN/PA/HI language
/// switcher (tongcut_l10n was unwired). Manual captions only —
/// auto captions are AI, skipped; the AiProvider hook is untouched.
class _FakeGateway implements MediaGateway {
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
  }) async => null;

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

const _srt =
    '1\n'
    '00:00:00,500 --> 00:00:02,000\n'
    'ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ\n'
    '\n'
    '2\n'
    '00:00:02,500 --> 00:00:05,250\n'
    'Second cue\n'
    'two lines\n'
    '\n';

void main() {
  group('SRT import/export (controller, undoable)', () {
    late EditorController controller;
    setUp(() => controller = EditorController(gateway: _FakeGateway()));
    tearDown(() => controller.dispose());

    test('import creates timed caption clips with current style', () {
      expect(controller.importSrt(_srt), 2);
      final clips = controller.clipsOfType(core.TrackType.caption);
      expect(clips, hasLength(2));
      expect(clips[0].start, const Duration(milliseconds: 500));
      expect(clips[0].end, const Duration(seconds: 2));
      expect(clips[0].text, 'ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ');
      expect(clips[1].text, 'Second cue\ntwo lines');
      expect(clips[0].properties['captionStyleId'], 'clean-box');
      expect(clips[0].properties['textBox'], isTrue);
      expect(controller.status, contains('Imported 2 caption cue(s)'));
      controller.undo();
      expect(controller.clipsOfType(core.TrackType.caption), isEmpty);
      controller.redo();
      expect(controller.clipsOfType(core.TrackType.caption), hasLength(2));
    });

    test('export round-trips canonical SRT byte-for-byte', () {
      controller.importSrt(_srt);
      expect(controller.exportSrt(), _srt);
    });

    test('malformed SRT rejected with line, nothing imported', () {
      final imported = controller.importSrt(
        '1\n00:00:02,000 --> 00:00:01,000\nBackwards\n',
      );
      expect(imported, 0);
      expect(controller.clipsOfType(core.TrackType.caption), isEmpty);
      expect(controller.status, contains('line 2'));
      expect(controller.status, contains('Nothing was imported'));
      expect(controller.importSrt('not srt at all'), 0);
      expect(controller.importSrt('   \n'), 0);
      expect(controller.status, contains('no cues'));
    });

    test('overlapping cues and existing-clip clash rejected', () {
      expect(
        controller.importSrt(
          '1\n00:00:00,000 --> 00:00:03,000\nA\n\n'
          '2\n00:00:02,000 --> 00:00:04,000\nB\n',
        ),
        0,
      );
      expect(controller.status, contains('overlaps cue 1'));
      expect(controller.importSrt(_srt), 2);
      // Re-importing the same file clashes with existing clips.
      expect(controller.importSrt(_srt), 0);
      expect(controller.status, contains('overlaps the existing caption'));
      expect(controller.clipsOfType(core.TrackType.caption), hasLength(2));
    });

    test('SRT file import/export via real files', () async {
      final dir = await Directory.systemTemp.createTemp('tongcut-srt');
      addTearDown(() => dir.delete(recursive: true));
      final source = File('${dir.path}/in.srt')..writeAsStringSync(_srt);
      expect(await controller.importSrtFile(source.path), 2);
      final out = '${dir.path}/nested/out.srt';
      expect(await controller.exportSrtFile(out), isTrue);
      expect(File(out).readAsStringSync(), _srt);
      expect(await controller.importSrtFile('${dir.path}/missing.srt'), 0);
      expect(controller.status, contains('Nothing was imported'));
    });

    test('export with no captions fails honestly, writes nothing', () async {
      expect(controller.exportSrt(), '');
      final dir = await Directory.systemTemp.createTemp('tongcut-srt-empty');
      addTearDown(() => dir.delete(recursive: true));
      expect(await controller.exportSrtFile('${dir.path}/x.srt'), isFalse);
      expect(File('${dir.path}/x.srt').existsSync(), isFalse);
      expect(controller.status, contains('No caption clips'));
    });
  });

  group('caption style presets', () {
    late EditorController controller;
    setUp(() => controller = EditorController(gateway: _FakeGateway()));
    tearDown(() => controller.dispose());

    test('apply restyles all clips, undoable, new clips inherit', () {
      controller.importSrt(_srt);
      final pop = text.captionPresetById('matte-lemon-pop')!;
      controller.applyCaptionStylePreset(pop);
      for (final clip in controller.clipsOfType(core.TrackType.caption)) {
        expect(clip.properties['captionStyleId'], 'matte-lemon-pop');
        expect(clip.properties['textColorArgb'], 0xFFE8E277);
        expect(clip.properties['captionAlign'], 'center');
        expect(clip.properties['captionPosition'], 'bottom');
        expect(
          (clip.properties['captionStrokeWidthFraction'] as double) * 1080,
          closeTo(6, 0.001),
        );
        // Full style JSON round-trips through the package model.
        final style = text.CaptionStyle.fromJson(
          (clip.properties['captionStyle'] as Map).cast<String, Object?>(),
        );
        expect(style, pop.style);
      }
      expect(controller.captionStylePreset.id, 'matte-lemon-pop');
      controller.undo();
      expect(
        controller
            .clipsOfType(core.TrackType.caption)
            .first
            .properties['captionStyleId'],
        'clean-box',
      );
    });

    test('preset chosen before any caption applies to manual add', () {
      controller.applyCaptionStylePreset(
        text.captionPresetById('gurmukhi-readable')!,
      );
      final clip = controller.addCaptionClip('ਪੰਜਾਬੀ ਕੈਪਸ਼ਨ');
      expect(clip!.properties['captionStyleId'], 'gurmukhi-readable');
      expect(clip.properties['fontId'], 'noto-sans-gurmukhi');
      expect(clip.properties['fontBold'], isTrue);
    });

    test('every preset maps to preview/export properties', () {
      for (final preset in text.captionStylePresets) {
        final props = captionStyleProperties(preset);
        expect(props['captionStyleId'], preset.id, reason: preset.id);
        expect(
          props['fontSizeFraction'],
          preset.style.fontSizePx / 1080,
          reason: preset.id,
        );
        expect(
          props['textColorArgb'],
          preset.style.color.argb,
          reason: preset.id,
        );
        expect(
          props['textBox'],
          preset.style.backgroundColor != null,
          reason: preset.id,
        );
      }
    });

    test('export planner burns preset style into drawtext', () async {
      controller.importSrt(_srt);
      controller.applyCaptionStylePreset(
        text.captionPresetById('matte-lemon-pop')!,
      );
      final asset = media.FfprobeParser.parseAsset(
        await _FakeGateway().probeJson('/media/base.mp4'),
        id: 'base',
        uri: '/media/base.mp4',
        importedAt: DateTime.utc(2026),
      );
      final project = controller.project.copyWith(
        timeline: core.Timeline(
          tracks: [
            core.Track(
              id: 'track-video',
              type: core.TrackType.video,
              name: 'Video',
              clips: [
                core.Clip(
                  id: 'base1',
                  start: Duration.zero,
                  duration: const Duration(seconds: 6),
                  mediaId: 'base',
                  label: 'Base',
                ),
              ],
            ),
            ...controller.timeline.tracks.where(
              (t) => t.type == core.TrackType.caption,
            ),
          ],
        ),
      );
      final plan = planExport(
        project: project,
        bin: {'base': asset},
        preset: ExportPreset(
          id: 'test',
          label: 'test',
          tier: ResolutionTier.p720,
          size: PlatformSize.landscape169,
          fps: 30,
          widthOverride: 1280,
          heightOverride: 720,
        ),
        tempOutputPath: '/tmp/n4c.mp4.part',
        bundledFontPaths: const {
          'noto-sans-bold': '/fonts/NotoSans-Bold.ttf',
          'noto-sans-gurmukhi-bold': '/fonts/NotoSansGurmukhi-Bold.ttf',
        },
      );
      final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
      // Matte Lemon, centred, bottom-anchored, black stroke.
      expect(graph, contains('fontcolor=0xE8E277@1'));
      expect(graph, contains('x=(w-text_w)/2'));
      expect(graph, contains('y=h-text_h-80'));
      expect(graph, contains('borderw=4'));
      expect(graph, contains('bordercolor=0x000000@1'));
      expect(graph, contains("text='ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ'"));
      // Gurmukhi cue resolves to the bundled Gurmukhi bold font.
      expect(graph, contains("fontfile='/fonts/NotoSansGurmukhi-Bold.ttf'"));
    });
  });

  group('EN/PA/HI locale controller', () {
    test('catalog strings + script fonts per locale', () {
      expect(const Strings(TongLocale.en)[L10nKey.newProject], 'New project');
      expect(const Strings(TongLocale.pa)[L10nKey.newProject], 'ਨਵਾਂ ਪ੍ਰੋਜੈਕਟ');
      expect(const Strings(TongLocale.hi)[L10nKey.newProject], 'नया प्रोजेक्ट');
      expect(fontFamilyForLocale(TongLocale.pa), 'Noto Sans Gurmukhi');
      expect(fontFamilyForLocale(TongLocale.hi), 'Noto Sans Devanagari');
      expect(fontFallbackForLocale(TongLocale.pa), [
        'Noto Sans',
        'Noto Sans Devanagari',
      ]);
      expect(StringCatalog.tongCut.isComplete, isTrue);
    });

    test('initial resolution: saved wins, script-aware OS fallback', () {
      expect(
        AppLocaleController.resolveInitial(
          saved: TongLocale.hi,
          osPreferences: ['pa-IN'],
        ),
        TongLocale.hi,
      );
      expect(
        AppLocaleController.resolveInitial(osPreferences: ['pa-IN']),
        TongLocale.pa,
      );
      // Shahmukhi Punjabi must not be served Gurmukhi strings.
      expect(
        AppLocaleController.resolveInitial(osPreferences: ['pa-Arab']),
        TongLocale.en,
      );
      expect(
        AppLocaleController.resolveInitial(osPreferences: ['fr-FR', 'hi-IN']),
        TongLocale.hi,
      );
    });

    test('choice persists to settings file and reads back', () async {
      final dir = await Directory.systemTemp.createTemp('tongcut-l10n');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/tongcut-settings.json');
      final controller = AppLocaleController(settingsFile: file);
      addTearDown(controller.dispose);
      controller.setLocale(TongLocale.pa);
      expect(controller.persistenceError, isNull);
      expect(AppLocaleController.readSavedLocale(file), TongLocale.pa);
      controller.setLocale(TongLocale.hi);
      expect(AppLocaleController.readSavedLocale(file), TongLocale.hi);
      // Malformed / unsupported saved values read as null (fallback).
      file.writeAsStringSync('{"languageTag": "pa-Arab"}');
      expect(AppLocaleController.readSavedLocale(file), isNull);
      file.writeAsStringSync('not json');
      expect(AppLocaleController.readSavedLocale(file), isNull);
    });

    test('Gurmukhi renders with bundled font (loaded, laid out)', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final loader = FontLoader('Noto Sans Gurmukhi')
        ..addFont(rootBundle.load('assets/fonts/NotoSansGurmukhi-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/NotoSansGurmukhi-Bold.ttf'));
      await loader.load();
      final painter = TextPainter(
        text: const TextSpan(
          text: 'ਪੰਜਾਬੀ ਕੈਪਸ਼ਨ ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ',
          style: TextStyle(
            fontFamily: 'Noto Sans Gurmukhi',
            fontSize: 32,
            color: Color(0xFFFFFFFF),
          ),
        ),
        textDirection: ui.TextDirection.ltr,
      )..layout();
      expect(painter.width, greaterThan(100));
      expect(painter.height, greaterThan(30));
      // Every Gurmukhi codepoint is in the bundled font's coverage
      // claim: the family the UI selects for pa is the loaded one.
      expect(fontFamilyForLocale(TongLocale.pa), 'Noto Sans Gurmukhi');
    });
  });

  group('language switcher + captions sheet (widget)', () {
    late Directory tempDir;
    late DraftStore store;
    final t0 = DateTime.utc(2026, 12, 26, 9);

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('tongcut-n4c-ui');
      store = DraftStore(tempDir, clock: () => t0);
    });
    tearDown(() async {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    testWidgets('home switches EN -> PA (Gurmukhi) -> HI -> EN', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final localeController = AppLocaleController();
      addTearDown(localeController.dispose);
      await tester.pumpWidget(
        TongCutApp(
          localeController: localeController,
          home: HomeScreen(store: store, clock: () => t0),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('New project'), findsWidgets);

      await tester.tap(find.byKey(const Key('home-settings')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('language-settings-sheet')), findsOneWidget);
      expect(find.text('ਪੰਜਾਬੀ'), findsOneWidget);
      expect(find.text('हिन्दी'), findsOneWidget);
      expect(find.byKey(const Key('language-honest-note')), findsOneWidget);

      await tester.tap(find.byKey(const Key('language-option-pa')));
      await tester.pumpAndSettle();
      expect(localeController.locale, TongLocale.pa);
      expect(find.text('ਸੈਟਿੰਗਾਂ'), findsOneWidget);
      expect(find.text('ਭਾਸ਼ਾ'), findsOneWidget);
      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.locale, const Locale('pa'));
      // Whole tree renders with the Gurmukhi family + fallbacks.
      final defaultStyle = tester
          .widgetList<DefaultTextStyle>(find.byType(DefaultTextStyle))
          .map((w) => w.style)
          .firstWhere((s) => s.fontFamily == 'Noto Sans Gurmukhi');
      expect(defaultStyle.fontFamilyFallback, contains('Noto Sans'));

      await tester.tap(find.byKey(const Key('language-option-hi')));
      await tester.pumpAndSettle();
      expect(find.text('सेटिंग'), findsOneWidget);
      expect(find.text('भाषा'), findsOneWidget);

      await tester.tap(find.byKey(const Key('language-option-en')));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      expect(find.text('New project'), findsWidgets);
    });

    testWidgets('captions sheet: paste SRT import, style, export preview', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1440, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = EditorController(gateway: _FakeGateway());
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: EditorScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      final tile = find.descendant(
        of: find.byKey(const Key('side-inspector')),
        matching: find.text('Captions'),
      );
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('captions-sheet')), findsOneWidget);
      expect(find.textContaining('Manual captions only'), findsOneWidget);
      expect(find.byKey(const Key('caption-style-sample')), findsOneWidget);

      // Apply a style first, then paste-import SRT.
      await tester.ensureVisible(
        find.byKey(const Key('caption-style-matte-lemon-pop')),
      );
      await tester.tap(find.byKey(const Key('caption-style-matte-lemon-pop')));
      await tester.pumpAndSettle();
      expect(controller.captionStylePreset.id, 'matte-lemon-pop');

      await tester.ensureVisible(find.byKey(const Key('srt-paste-field')));
      await tester.enterText(find.byKey(const Key('srt-paste-field')), _srt);
      await tester.ensureVisible(find.byKey(const Key('srt-import-paste')));
      await tester.tap(find.byKey(const Key('srt-import-paste')));
      await tester.pumpAndSettle();
      final clips = controller.clipsOfType(core.TrackType.caption);
      expect(clips, hasLength(2));
      expect(clips.first.properties['captionStyleId'], 'matte-lemon-pop');
      // Sheet closed on successful import; preview overlay shows
      // the first cue at the playhead... playhead is 0, first cue
      // starts at 0.5s, so move it and check the overlay.
      controller.setPlayhead(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(
        find.byKey(Key('preview-overlay-${clips.first.id}')),
        findsOneWidget,
      );
      expect(find.text('ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ'), findsWidgets);

      // Reopen and preview the SRT export.
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('srt-export-preview')));
      await tester.tap(find.byKey(const Key('srt-export-preview')));
      await tester.pumpAndSettle();
      final preview = tester.widget<SelectableText>(
        find.byKey(const Key('srt-export-preview-text')),
      );
      expect(preview.data, _srt);
    });
  });
}
