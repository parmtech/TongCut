import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_dialog.dart';
import 'package:tongcut/home/draft_store.dart';
import 'package:tongcut/l10n/app_locale.dart';
import 'package:tongcut/main.dart';
import 'package:tongcut/screens/home_screen.dart';
import 'package:tongcut/screens/settings_screen.dart';
import 'package:tongcut/settings/app_settings.dart';
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';

/// Settings slice: real Settings screen (language + export
/// defaults + proxy + autosave + storage/cache + accessibility +
/// privacy + about/licences), persisted in the shared settings
/// file without erasing the language key (or vice versa).
void main() {
  group('AppSettings model + persistence', () {
    late Directory dir;
    late File file;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('tongcut-settings');
      file = File('${dir.path}/tongcut-settings.json');
    });
    tearDown(() async {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('defaults: 720p MP4 H.264, proxy/autosave/large-text on', () {
      const s = AppSettings();
      expect(s.exportTier, ResolutionTier.p720);
      expect(s.exportFormatId, 'mp4-h264');
      expect(s.proxyEditing, isTrue);
      expect(s.autosave, isTrue);
      expect(s.respectLargeText, isTrue);
    });

    test('round-trip through JSON', () {
      const s = AppSettings(
        exportTier: ResolutionTier.p4k,
        exportFormatId: 'webm-vp9',
        proxyEditing: false,
        autosave: false,
        respectLargeText: false,
      );
      expect(AppSettings.fromJson(s.toJson()), s);
    });

    test('corrupt/unknown values fall back field by field', () {
      final s = AppSettings.fromJson({
        'exportTier': 'p99k',
        'exportFormatId': 42,
        'proxyEditing': 'yes',
        'autosave': false,
      });
      expect(s.exportTier, ResolutionTier.p720);
      expect(s.exportFormatId, 'mp4-h264');
      expect(s.proxyEditing, isTrue);
      expect(s.autosave, isFalse);
    });

    test('settings and language share one file, neither erases', () {
      final settings = AppSettingsController(settingsFile: file);
      final locale = AppLocaleController(settingsFile: file);
      addTearDown(settings.dispose);
      addTearDown(locale.dispose);
      settings.update(
        const AppSettings(exportTier: ResolutionTier.p1080, autosave: false),
      );
      locale.setLocale(TongLocale.pa);
      var decoded = jsonDecode(file.readAsStringSync()) as Map;
      expect(decoded['languageTag'], 'pa-Guru');
      expect(decoded['exportTier'], 'p1080');
      expect(decoded['autosave'], isFalse);
      // And the other order: language first, then settings.
      locale.setLocale(TongLocale.hi);
      settings.update(settings.settings.copyWith(exportFormatId: 'mp4-h265'));
      decoded = jsonDecode(file.readAsStringSync()) as Map;
      expect(decoded['languageTag'], 'hi-Deva');
      expect(decoded['exportFormatId'], 'mp4-h265');
      expect(
        AppSettingsController.readSaved(file).exportTier,
        ResolutionTier.p1080,
      );
      expect(AppLocaleController.readSavedLocale(file), TongLocale.hi);
    });

    test('about version matches pubspec', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('version: $kTongCutVersion'));
    });
  });

  group('storage / cache', () {
    late Directory dir;
    late Directory drafts;
    late Directory temp;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('tongcut-storage');
      drafts = Directory('${dir.path}/drafts')..createSync();
      temp = Directory('${dir.path}/temp')..createSync();
      File('${drafts.path}/keep.tongcut').writeAsBytesSync(List.filled(100, 1));
      Directory('${dir.path}/cache').createSync();
      File('${dir.path}/cache/proxy.mp4').writeAsBytesSync(List.filled(50, 1));
      File('${temp.path}/tongcut-preview-audio-1.wav')
          .writeAsBytesSync(List.filled(30, 1));
      File('${temp.path}/tongcut-sample-1.mp4')
          .writeAsBytesSync(List.filled(20, 1));
      File('${temp.path}/unrelated.txt').writeAsBytesSync(List.filled(999, 1));
    });
    tearDown(() async {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('sizes measured, clear frees cache only', () {
      expect(directorySizeBytes(drafts), 100);
      expect(cacheSizeBytes(draftsRoot: drafts, systemTemp: temp), 100);
      final freed = clearCache(draftsRoot: drafts, systemTemp: temp);
      expect(freed, 100);
      expect(cacheSizeBytes(draftsRoot: drafts, systemTemp: temp), 0);
      // Drafts and unrelated temp files untouched.
      expect(File('${drafts.path}/keep.tongcut').existsSync(), isTrue);
      expect(File('${temp.path}/unrelated.txt').existsSync(), isTrue);
    });

    test('formatBytes', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(512), '512 B');
      expect(formatBytes(1536), '1.5 KB');
      expect(formatBytes(5 * 1024 * 1024), '5.0 MB');
    });
  });

  group('wiring', () {
    test('proxy toggle drives preview proxy scale', () {
      final controller = EditorController();
      addTearDown(controller.dispose);
      expect(controller.previewProxyScale, 0.5);
      controller.proxyEditingEnabled = false;
      expect(controller.previewProxyScale, 1.0);
      controller.proxyEditingEnabled = true;
      expect(controller.previewProxyScale, 0.5);
    });

    testWidgets('export dialog preselects settings defaults', (tester) async {
      ExportSelection? picked;
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () async {
                  picked = await showDialog<ExportSelection>(
                    context: context,
                    builder: (_) => ExportDialog(
                      initialFormatId: 'mp4-h265',
                      initialTier: ResolutionTier.p1080,
                      duration: const Duration(seconds: 10),
                      presetFor: (sel) => ExportPreset(
                        id: 'test',
                        label: 'test',
                        tier: sel.tier,
                        videoCodec: sel.format.codec,
                        container: sel.format.container,
                      ),
                      checkCapability: (preset) async => CapabilityReport(
                        preset: preset,
                        verdict: CapabilityVerdict.ok,
                        issues: const [],
                      ),
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final formatChip = tester.widget<ChoiceChip>(
        find.byKey(const Key('export-format-mp4-h265')),
      );
      expect(formatChip.selected, isTrue);
      final tierChip = tester.widget<ChoiceChip>(
        find.byKey(const Key('export-tier-1080p')),
      );
      expect(tierChip.selected, isTrue);
      await tester.tap(find.byKey(const Key('export-confirm')));
      await tester.pumpAndSettle();
      expect(picked?.format.id, 'mp4-h265');
      expect(picked?.tier, ResolutionTier.p1080);
    });
  });

  group('Settings screen (widget)', () {
    late Directory dir;
    late DraftStore store;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('tongcut-settings-ui');
      store = DraftStore(
        Directory('${dir.path}/drafts')..createSync(),
        clock: () => DateTime.utc(2026, 12, 27),
      );
      Directory('${dir.path}/cache').createSync();
      File('${dir.path}/cache/x.bin').writeAsBytesSync(List.filled(2048, 1));
    });
    tearDown(() async {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    testWidgets('home -> settings: all sections, controls persist', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 4600); // slice 14: crash controls grew Privacy
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final file = File('${dir.path}/tongcut-settings.json');
      final locale = AppLocaleController(settingsFile: file);
      final settings = AppSettingsController(settingsFile: file);
      addTearDown(locale.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        TongCutApp(
          localeController: locale,
          settingsController: settings,
          home: HomeScreen(store: store),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('home-settings')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings-screen')), findsOneWidget);
      expect(find.byKey(const Key('language-option-pa')), findsOneWidget);
      expect(find.byKey(const Key('settings-proxy-toggle')), findsOneWidget);
      expect(find.byKey(const Key('settings-autosave-toggle')), findsOneWidget);
      expect(
        find.byKey(const Key('settings-large-text-toggle')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('settings-privacy-offline')), findsOneWidget);
      expect(find.byKey(const Key('settings-about-version')), findsOneWidget);
      expect(find.textContaining(kTongCutVersion), findsOneWidget);
      expect(find.byKey(const Key('settings-cache-size')), findsOneWidget);
      // Cache size includes any real TongCut temp artefacts on
      // this host, so assert a formatted size, not an exact one
      // (exact measurement is unit-tested above with injection).
      expect(find.textContaining(RegExp(r'(B|KB|MB|GB)$')), findsWidgets);

      // Change export defaults + toggles; all persist.
      await tester.tap(find.byKey(const Key('settings-export-tier-1080p')));
      await tester.tap(
        find.byKey(const Key('settings-export-format-mp4-h265')),
      );
      await tester.tap(find.byKey(const Key('settings-proxy-toggle')));
      await tester.tap(find.byKey(const Key('settings-autosave-toggle')));
      await tester.pumpAndSettle();
      expect(settings.settings.exportTier, ResolutionTier.p1080);
      expect(settings.settings.exportFormatId, 'mp4-h265');
      expect(settings.settings.proxyEditing, isFalse);
      expect(settings.settings.autosave, isFalse);
      final saved = AppSettingsController.readSaved(file);
      expect(saved, settings.settings);

      // Licence notice expands.
      await tester.ensureVisible(
        find.byKey(const Key('settings-licence-FFmpeg')),
      );
      await tester.tap(find.byKey(const Key('settings-licence-FFmpeg')));
      await tester.pumpAndSettle();
      expect(find.textContaining('LGPL'), findsWidgets);

      // Clear cache with confirmation.
      await tester.ensureVisible(find.byKey(const Key('settings-clear-cache')));
      await tester.tap(find.byKey(const Key('settings-clear-cache')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-clear-cache-confirm')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings-storage-note')), findsOneWidget);
      expect(Directory('${dir.path}/cache').existsSync(), isFalse);
      expect(store.root.existsSync(), isTrue);
    });

    testWidgets('large-text respect pins scale only when off', (tester) async {
      final settings = AppSettingsController(
        initial: const AppSettings(respectLargeText: false),
      );
      addTearDown(settings.dispose);
      double? seenScale;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: TongCutApp(
            settingsController: settings,
            home: Builder(
              builder: (context) {
                seenScale = MediaQuery.textScalerOf(context).scale(10) / 10;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(seenScale, 1.0);
      settings.update(settings.settings.copyWith(respectLargeText: true));
      await tester.pumpAndSettle();
      expect(seenScale, 2.0);
    });

    testWidgets('settings screen standalone without drafts root', (
      tester,
    ) async {
      final locale = AppLocaleController();
      final settings = AppSettingsController();
      addTearDown(locale.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: SettingsScreen(
            localeController: locale,
            settingsController: settings,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('settings-storage-unavailable')),
        200,
      );
      expect(
        find.byKey(const Key('settings-storage-unavailable')),
        findsOneWidget,
      );
    });
  });
}
