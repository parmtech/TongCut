import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/beauty/beauty_shader.dart';
import 'package:tongcut/settings/crash_reports.dart';
import 'package:tongcut/settings/native_crash.dart';
import 'package:tongcut_beauty/tongcut_beauty.dart';

/// Slice C hardening tests: GPU beauty shader contract, native
/// crash ingest. Synthetic fixtures only; no device, no real face.
void main() {
  group('GPU beauty shader contract', () {
    test('frag uniform order matches Dart packing list', () {
      final frag = File('shaders/tongcut_beauty.frag').readAsStringSync();
      final declared = RegExp(r'uniform\s+\w+\s+(\w+);')
          .allMatches(frag)
          .map((m) => m.group(1)!)
          .where((name) => name != 'uTex')
          .toList();
      expect(declared, kBeautyShaderUniforms);
      expect(frag, contains('uniform sampler2D uTex;'));
    });

    test('uniform packing: size, face box, strengths, colours', () {
      final settings = BeautySettings(
        strengths: const {
          BeautyParameter.skinSmooth: 70,
          BeautyParameter.lipstick: 60,
          BeautyParameter.portraitLight: 40,
        },
        colours: {BeautyColourSlot.lipstick: RgbaColor.fromHex('#B03060')},
      );
      final face = syntheticFace(cx: 0.5, cy: 0.5, rx: 0.25, ry: 0.3);
      final v = beautyShaderUniformValues(
        settings,
        width: 640,
        height: 360,
        face: face,
      );
      // 2+4+4+4+4+4+4+4+4 = 34 floats.
      expect(v, hasLength(34));
      expect(v[0], 640);
      expect(v[1], 360);
      expect(v[6], 1); // uFacePresent
      expect(v[9], closeTo(0.4, 1e-9)); // portrait light
      expect(v[10], closeTo(0.7, 1e-9)); // skin smooth
      expect(v[15], closeTo(0.6, 1e-9)); // lipstick (uDetail.y)
      expect(v[26], closeTo(0xB0 / 255, 1e-6)); // lip colour r
    });

    test('no face packs facePresent=0 (landmark passes no-op)', () {
      final v = beautyShaderUniformValues(
        BeautySettings.identity,
        width: 320,
        height: 180,
      );
      expect(v[6], 0);
      expect(v.sublist(2, 6), [0, 0, 0, 0]);
    });

    test('shader asset is registered in pubspec', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('- shaders/tongcut_beauty.frag'));
    });
  });

  group('native crash ingest (9.4)', () {
    late Directory dir;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('tongcut-native-crash-');
    });
    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    void writeRaw(String name, String body) =>
        File('${dir.path}/$name').writeAsStringSync(body);

    test('consent on: captured redacted, raw deleted, notice pending', () {
      writeRaw(
        'native-crash-123.txt',
        'kind=signal-11\nNative signal 11 at /home/someone/secret/clip.mp4\n',
      );
      final store = CrashReportStore(dir, enabled: true);
      final result = ingestNativeCrashFiles(store);
      expect(result.captured, 1);
      expect(File('${dir.path}/native-crash-123.txt').existsSync(), isFalse);
      final report = store.latest!;
      expect(report.source, 'native');
      expect(report.error, contains('signal-11'));
      expect(report.stack, isNot(contains('/home/someone')));
      expect(report.stack, isNot(contains('clip.mp4')));
      expect(store.hasPendingNotice, isTrue);
    });

    test('consent off: raw deleted, nothing captured', () {
      writeRaw('native-crash-124.txt', 'kind=seh-0xc0000005\ndetail\n');
      final store = CrashReportStore(dir, enabled: false);
      final result = ingestNativeCrashFiles(store);
      expect(result.captured, 0);
      expect(result.droppedNoConsent, 1);
      expect(store.count, 0);
      expect(File('${dir.path}/native-crash-124.txt').existsSync(), isFalse);
    });

    test('no raw files: zero result, no throw', () {
      final store = CrashReportStore(dir, enabled: true);
      final result = ingestNativeCrashFiles(store);
      expect(result.captured, 0);
      expect(store.count, 0);
    });

    test('bridge install without runner handler returns false', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final bridge = NativeCrashBridge();
      expect(await bridge.install(directory: dir, enabled: true), isFalse);
    });
  });
}
