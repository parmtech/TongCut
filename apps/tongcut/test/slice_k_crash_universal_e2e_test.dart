import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/e2e/binary_e2e.dart';
import 'package:tongcut/settings/crash_reports.dart';
import 'package:tongcut/settings/native_crash.dart';

/// Slice K: 9.4 local crash grouping/fingerprint + symbolication-
/// ready format + dedupe counts; 9.7 bounded binary-e2e timeout.
/// (9.5 universal macOS is covered by the patcher self-test +
/// verify-universal-macos.sh fixtures in CI; no Dart surface
/// changed there beyond the existing Abi beauty gate.)
/// Device/simulator: NOT RUN here — host unit tests only.
void main() {
  group('crash fingerprint + grouping (9.4)', () {
    test('same crash, different addresses/ids/hooks groups together', () {
      final frames = parseCrashFrames(
        '#0 EditorController.export (package:tongcut/editor.dart:10:3)\n'
        '#1 main (package:tongcut/main.dart:5:1)',
      );
      final a = crashFingerprint(
        error: 'StateError: boom at 0x7f1234 id 123456789',
        frames: frames,
      );
      final b = crashFingerprint(
        error: 'StateError: boom at 0xdeadbeef id 987654321',
        frames: parseCrashFrames(
          '#0 EditorController.export (package:tongcut/editor.dart:99:1)\n'
          '#1 main (package:tongcut/main.dart:5:1)',
        ),
      );
      expect(a, b);
      expect(a, matches(RegExp(r'^[0-9a-f]{16}$')));
    });

    test('different error or top frame is a different group', () {
      final frames = parseCrashFrames(
        '#0 EditorController.export (package:tongcut/editor.dart:10:3)',
      );
      final base = crashFingerprint(error: 'StateError: e0', frames: frames);
      expect(
        crashFingerprint(error: 'StateError: e1', frames: frames),
        isNot(base),
      );
      expect(
        crashFingerprint(
          error: 'StateError: e0',
          frames: parseCrashFrames(
            '#0 EditorController.import (package:tongcut/editor.dart:10:3)',
          ),
        ),
        isNot(base),
      );
    });

    test('frame parsing: native, Dart, Apple, Java shapes', () {
      final frames = parseCrashFrames(
        'frame=libavcodec.so+0x1a2b3c\n'
        'frame=0x7f0000 libtongcut_crash.so+0x42 (handler)\n'
        '#0 EditorController.export (package:tongcut/editor.dart:10:3)\n'
        '3   Runner   0x0000000102ab3cd0  main + 1234\n'
        'au.parmtech.tongcut.MainActivity.onCreate(MainActivity.kt:42)\n'
        'not a frame line',
      );
      expect(frames, hasLength(5));
      expect(frames[0].module, 'libavcodec.so');
      expect(frames[0].offset, '0x1a2b3c');
      expect(frames[1].module, 'libtongcut_crash.so');
      expect(frames[1].symbol, 'handler');
      expect(frames[2].symbol, 'EditorController.export');
      expect(frames[3].module, 'Runner');
      expect(frames[3].offset, '0x4d2');
      expect(frames[4].symbol, endsWith('MainActivity.onCreate'));
    });
  });

  group('dedupe store (9.4)', () {
    late Directory dir;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('tongcut-slice-k');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    CrashReportStore store({bool enabled = true}) {
      var tick = 0;
      final s = CrashReportStore(
        Directory('${dir.path}/crash-reports'),
        enabled: enabled,
        clock: () => DateTime.utc(2027, 1, 2).add(Duration(seconds: tick++)),
        osDescription: 'linux test',
      );
      addTearDown(s.dispose);
      return s;
    }

    test('repeat crash folds into one file with occurrence count', () {
      final s = store();
      final stack = StackTrace.fromString(
        '#0 EditorController.export (package:tongcut/editor.dart:10:3)',
      );
      final first = s.capture(
        StateError('boom 0x1111'),
        stack,
        source: 'flutter',
      )!;
      s.dismissPendingNotice();
      final second = s.capture(
        StateError('boom 0x2222'),
        stack,
        source: 'zone',
      )!;
      expect(s.count, 1, reason: 'dedupe writes no second file');
      expect(second.id, first.id);
      expect(second.occurrences, 2);
      expect(second.fingerprint, first.fingerprint);
      expect(s.hasPendingNotice, isTrue, reason: 'repeat re-arms notice');
      expect(s.totalOccurrences, 2);
      final groups = s.groups();
      expect(groups, hasLength(1));
      expect(groups.single.occurrences, 2);
      expect(groups.single.firstSeen, first.timestamp);
      expect(groups.single.lastSeen.isAfter(groups.single.firstSeen), isTrue);
      // On-disk v2 symbolication-ready format.
      final decoded =
          jsonDecode(first.file.readAsStringSync()) as Map<String, Object?>;
      expect(decoded['version'], 2);
      expect(decoded['fingerprint'], first.fingerprint);
      expect(decoded['occurrences'], 2);
      expect(decoded['buildId'], isNotEmpty);
      expect(decoded['abi'], isNotEmpty);
      final frames = decoded['frames']! as List;
      expect(frames, hasLength(1));
      expect((frames.single as Map)['symbol'], 'EditorController.export');
      expect(second.text, contains('Group: ${first.fingerprint}'));
      expect(second.text, contains('seen 2 times'));
    });

    test('distinct crashes stay distinct groups, newest first', () {
      final s = store();
      s.capture(StateError('alpha'), null, source: 'zone');
      s.capture(StateError('beta'), null, source: 'zone');
      s.capture(StateError('alpha'), null, source: 'zone');
      expect(s.count, 2);
      expect(s.totalOccurrences, 3);
      final groups = s.groups();
      expect(groups, hasLength(2));
      expect(groups.first.latest.error, contains('alpha'));
      expect(groups.first.occurrences, 2);
    });

    test('v1 report file parses with recomputed fingerprint/frames', () {
      final crashDir = Directory('${dir.path}/crash-reports')
        ..createSync(recursive: true);
      final file = File('${crashDir.path}/crash-1-0.json')
        ..writeAsStringSync(
          jsonEncode({
            'format': 'tongcut-crash-report',
            'version': 1,
            'id': 'crash-1-0',
            'timestamp': '2026-12-29T00:00:00.000Z',
            'source': 'zone',
            'appVersion': '1.0.0+1',
            'os': 'linux',
            'error': 'StateError: old boom',
            'stack':
                '#0 EditorController.export '
                '(package:tongcut/editor.dart:10:3)',
          }),
        );
      final parsed = CrashReport.tryParse(file)!;
      expect(parsed.fingerprint, matches(RegExp(r'^[0-9a-f]{16}$')));
      expect(parsed.frames.single.symbol, 'EditorController.export');
      expect(parsed.occurrences, 1);
    });

    test('native raw v2 ingest: kind/fault/frames structured', () {
      final s = store();
      s.directory.createSync(recursive: true);
      File('${s.directory.path}/native-crash-123.txt').writeAsStringSync(
        'kind=signal-11\n'
        'signal=11\n'
        'fault=0xdeadbeef\n'
        'frame=libavcodec.so+0x1a2b3c\n'
        'Native signal captured by TongCut NDK crash handler.\n',
      );
      final result = ingestNativeCrashFiles(s);
      expect(result.captured, 1);
      final report = s.latest!;
      expect(report.source, 'native');
      expect(report.nativeKind, 'signal-11');
      expect(report.faultAddress, '0xdeadbeef');
      expect(report.frames.single.module, 'libavcodec.so');
      expect(report.frames.single.offset, '0x1a2b3c');
      expect(report.text, contains('libavcodec.so+0x1a2b3c'));
      // Same native crash again dedupes by module+offset.
      File('${s.directory.path}/native-crash-124.txt').writeAsStringSync(
        'kind=signal-11\n'
        'signal=11\n'
        'fault=0x1234\n'
        'frame=libavcodec.so+0x1a2b3c\n',
      );
      ingestNativeCrashFiles(s);
      expect(s.count, 1);
      expect(s.latest!.occurrences, 2);
    });
  });

  group('bounded binary e2e timeout (9.7)', () {
    test('default 240s, env override, invalid falls back', () {
      expect(
        binaryE2eTimeout(environment: const {}),
        const Duration(seconds: 240),
      );
      expect(
        binaryE2eTimeout(
          environment: const {'TONGCUT_E2E_TIMEOUT_SECONDS': '300'},
        ),
        const Duration(seconds: 300),
      );
      expect(
        binaryE2eTimeout(
          environment: const {'TONGCUT_E2E_TIMEOUT_SECONDS': 'junk'},
        ),
        const Duration(seconds: 240),
      );
      expect(
        binaryE2eTimeout(
          environment: const {'TONGCUT_E2E_TIMEOUT_SECONDS': '0'},
        ),
        const Duration(seconds: 240),
      );
    });
  });
}
