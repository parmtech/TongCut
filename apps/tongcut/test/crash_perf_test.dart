import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/l10n/app_locale.dart';
import 'package:tongcut/main.dart';
import 'package:tongcut/perf/perf_gate.dart';
import 'package:tongcut/screens/settings_screen.dart';
import 'package:tongcut/settings/app_settings.dart';
import 'package:tongcut/settings/crash_reports.dart';
import 'package:tongcut/share/share_sheet.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';

/// Slice 14: opt-in crash reporting (OFF by default, local only,
/// redacted, bounded, share only by explicit tap) + perf-gate
/// comparison logic. The measured host harness itself is
/// test/perf_gate_test.dart (env-gated; CI perf-gates workflow).
/// Device: NOT RUN.
class _FakeShare implements ShareService {
  String? sharedPath;
  @override
  SharePlatform get platform => SharePlatform.linux;
  @override
  bool get hasNativeShareSheet => false;
  @override
  Future<ShareResult> shareFile(
    String path, {
    String? subject,
    String? text,
  }) async {
    sharedPath = path;
    return ShareResult(
      outcome: ShareOutcome.fallbackPathCopied,
      path: path,
      message: 'copied',
    );
  }
}

void main() {
  group('crash redaction', () {
    test('paths, media names and emails never survive', () {
      final raw =
          'failed opening /home/raman/Videos/Wedding Final.mp4 and '
          '/Users/raman/Library/Application Support/TongCut/drafts/x.tongcut '
          r'C:\Users\raman\Pictures\IMG_0001.jpg '
          'file:///storage/emulated/0/DCIM/clip.mov '
          'bare song.mp3 and photo.png, mail raman@example.com';
      final redacted = redactCrashText(raw);
      for (final leak in [
        'raman',
        'Wedding',
        'IMG_0001',
        'clip.mov',
        'song.mp3',
        'photo.png',
        'example.com',
        '/home/',
        'C:',
      ]) {
        expect(redacted, isNot(contains(leak)), reason: leak);
      }
      expect(redacted, contains('<path>'));
    });

    test('stack keeps package locations', () {
      final redacted = redactCrashText(
        '#0 main (package:tongcut/main.dart:42)\n'
        '#1 _run (/home/raman/app/lib/main.dart:7)',
      );
      expect(redacted, contains('package:tongcut/main.dart:42'));
      expect(redacted, isNot(contains('/home/raman')));
    });
  });

  group('crash store', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('tongcut-crash');
    });
    tearDown(() async {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    CrashReportStore store({bool enabled = false}) => CrashReportStore(
      Directory('${dir.path}/crash-reports'),
      enabled: enabled,
      clock: () => DateTime.utc(2026, 12, 29, 12),
      osDescription: 'linux test',
    );

    test('opt-out: capture writes no file at all', () {
      final s = store();
      addTearDown(s.dispose);
      expect(
        s.capture(
          StateError('boom /home/x/a.mp4'),
          StackTrace.current,
          source: 'zone',
        ),
        isNull,
      );
      expect(s.count, 0);
      expect(s.hasPendingNotice, isFalse);
      expect(Directory('${dir.path}/crash-reports').existsSync(), isFalse);
    });

    test('opt-in: bounded redacted report + pending notice', () {
      final s = store(enabled: true);
      addTearDown(s.dispose);
      final report = s.capture(
        StateError('boom /home/raman/Videos/a.mp4'),
        StackTrace.current,
        source: 'flutter',
      );
      expect(report, isNotNull);
      expect(s.count, 1);
      expect(s.hasPendingNotice, isTrue);
      final onDisk = report!.file.readAsStringSync();
      expect(onDisk, isNot(contains('raman')));
      expect(onDisk, isNot(contains('a.mp4')));
      expect(onDisk.length, lessThanOrEqualTo(kCrashReportMaxBytes));
      final decoded = jsonDecode(onDisk) as Map;
      expect(decoded['format'], 'tongcut-crash-report');
      expect(decoded['appVersion'], kTongCutVersion);
      // Dismiss keeps the report, clears the notice.
      s.dismissPendingNotice();
      expect(s.hasPendingNotice, isFalse);
      expect(s.count, 1);
      // Delete removes everything.
      expect(s.deleteAll(), 1);
      expect(s.count, 0);
      expect(s.latest, isNull);
    });

    test('rotation keeps at most the bounded count', () {
      var tick = 0;
      final s = CrashReportStore(
        Directory('${dir.path}/crash-reports'),
        enabled: true,
        clock: () => DateTime.utc(2026, 12, 29).add(Duration(seconds: tick++)),
        osDescription: 'linux test',
      );
      addTearDown(s.dispose);
      for (var i = 0; i < kCrashReportMaxCount + 5; i++) {
        expect(s.capture(StateError('e$i'), null, source: 'zone'), isNotNull);
      }
      expect(s.count, kCrashReportMaxCount);
    });

    test('capture failure is swallowed, never throws', () {
      // Directory path is a file: createSync must fail inside.
      final blocker = File('${dir.path}/blocker')..writeAsStringSync('x');
      final s = CrashReportStore(
        Directory(blocker.path),
        enabled: true,
        osDescription: 'linux test',
      );
      addTearDown(s.dispose);
      expect(s.capture(StateError('boom'), null, source: 'zone'), isNull);
    });

    test('export text file only on explicit call', () {
      final s = store(enabled: true);
      addTearDown(s.dispose);
      final report = s.capture(StateError('boom'), null, source: 'zone')!;
      expect(
        Directory('${dir.path}/crash-reports')
            .listSync()
            .where((f) => f.path.endsWith('.txt')),
        isEmpty,
      );
      final exported = s.exportTextFile(report);
      expect(exported, isNotNull);
      expect(exported!.readAsStringSync(), contains('TongCut crash report'));
    });
  });

  group('settings toggle', () {
    test('crashReporting defaults off, round-trips, tolerant parse', () {
      expect(const AppSettings().crashReporting, isFalse);
      const on = AppSettings(crashReporting: true);
      expect(AppSettings.fromJson(on.toJson()), on);
      expect(
        AppSettings.fromJson({'crashReporting': 'yes'}).crashReporting,
        isFalse,
      );
    });

    testWidgets('toggle persists and gates capture; view/share/delete', (
      tester,
    ) async {
      final dir = Directory.systemTemp.createTempSync('tongcut-crash-ui');
      addTearDown(() => dir.deleteSync(recursive: true));
      final settingsFile = File('${dir.path}/tongcut-settings.json');
      final settings = AppSettingsController(settingsFile: settingsFile);
      final locale = AppLocaleController();
      final store = CrashReportStore(
        Directory('${dir.path}/crash-reports'),
        osDescription: 'linux test',
      );
      final share = _FakeShare();
      addTearDown(settings.dispose);
      addTearDown(locale.dispose);
      addTearDown(store.dispose);
      // App shell syncs consent from settings (as in main).
      settings.addListener(
        () => store.enabled = settings.settings.crashReporting,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: SettingsScreen(
            localeController: locale,
            settingsController: settings,
            crashStore: store,
            shareService: share,
          ),
        ),
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('settings-crash-toggle')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings-crash-count')), findsOneWidget);
      // Off: capture is a no-op.
      expect(store.capture(StateError('x'), null, source: 'zone'), isNull);

      await tester.tap(find.byKey(const Key('settings-crash-toggle')));
      await tester.pumpAndSettle();
      expect(settings.settings.crashReporting, isTrue);
      expect(
        jsonDecode(settingsFile.readAsStringSync())['crashReporting'],
        isTrue,
      );
      expect(store.enabled, isTrue);
      expect(
        store.capture(StateError('boom'), null, source: 'zone'),
        isNotNull,
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('settings-crash-view')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('crash-report-dialog')), findsOneWidget);
      expect(find.byKey(const Key('crash-report-text')), findsOneWidget);
      await tester.tap(find.byKey(const Key('crash-report-share')));
      await tester.pumpAndSettle();
      expect(share.sharedPath, endsWith('.txt'));
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('settings-crash-delete')));
      await tester.pumpAndSettle();
      expect(store.count, 0);
      expect(find.byKey(const Key('settings-crash-note')), findsOneWidget);
    });

    testWidgets('next-launch banner: view/dismiss/delete', (tester) async {
      final dir = Directory.systemTemp.createTempSync('tongcut-crash-banner');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = CrashReportStore(
        Directory('${dir.path}/crash-reports'),
        enabled: true,
        osDescription: 'linux test',
      );
      addTearDown(store.dispose);
      store.capture(StateError('last time'), null, source: 'zone');

      await tester.pumpWidget(
        TongCutApp(
          crashStore: store,
          settingsController: AppSettingsController(
            initial: const AppSettings(crashReporting: true),
          ),
          home: Column(
            children: [
              CrashNoticeBanner(store: store),
              const Expanded(child: SizedBox()),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('crash-notice-banner')), findsOneWidget);
      await tester.tap(find.byKey(const Key('crash-notice-dismiss')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('crash-notice-banner')), findsNothing);
      expect(store.count, 1, reason: 'dismiss keeps the report');
    });

    test('new crash strings exist EN/PA/HI', () {
      for (final source in [
        'Crash report',
        'View report',
        'Share report',
        'Delete reports',
        'Dismiss',
        'Save crash reports on this device',
        'Saved crash reports: {0}',
        'No crash reports saved.',
        'Crash reports deleted.',
      ]) {
        expect(uiStringCatalog.containsKey(source), isTrue, reason: source);
        expect(
          const UiStrings(TongLocale.pa)(source),
          isNot(startsWith('⟦?⟧')),
        );
        expect(
          const UiStrings(TongLocale.hi)(source),
          isNot(startsWith('⟦?⟧')),
        );
      }
    });
  });

  group('perf gate logic', () {
    PerfMeasurement m(String name, double median) => PerfMeasurement(
      name: name,
      medianMs: median,
      minMs: median,
      iterations: 7,
      unit: 'x',
    );

    test('median', () {
      expect(perfMedian([3, 1, 2]), 2);
      expect(perfMedian([4, 1, 3, 2]), 2.5);
    });

    test('only large regressions fail; noise floor protects small', () {
      final results = comparePerfBaseline(
        [m('a', 150), m('b', 250), m('c', 3)],
        {'a': 100, 'b': 100, 'c': 1},
      );
      expect(results.map((r) => r.regressed), [false, true, false]);
    });

    test('missing baseline / unmeasured workload fail', () {
      final results = comparePerfBaseline([m('new', 10)], {'old': 10});
      expect(results.every((r) => r.regressed), isTrue);
      expect(results, hasLength(2));
    });

    test('baseline parse + results json round-trip', () {
      final json = perfResultsJson(
        measurements: [m('a', 12.3456)],
        hostLabel: 'test host',
        measuredAt: DateTime.utc(2026, 12, 29),
      );
      expect(parsePerfBaseline(json), {'a': 12.346});
      expect(() => parsePerfBaseline('{}'), throwsFormatException);
      expect(
        () => parsePerfBaseline('{"workloads":{"a":{"medianMs":0}}}'),
        throwsFormatException,
      );
    });
  });
}
