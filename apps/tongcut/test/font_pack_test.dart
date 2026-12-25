import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/font_pack.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;

/// K2 bundled OFL font pack: catalogue, script detection, install,
/// and drawtext wiring in the export planner. Real burn-in on the
/// bundled Android FFmpeg is proven by the emulator smoke in CI
/// (native/ffmpeg/scripts/emulator-smoke.sh); here the Dart contract
/// is pinned down.
class FakeBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    final bytes = Uint8List.fromList(key.codeUnits);
    return ByteData.view(bytes.buffer);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('pack catalogue: 7 OFL fonts, unique ids, asset files exist', () {
    expect(bundledFonts, hasLength(7));
    expect(bundledFonts.map((f) => f.id).toSet(), hasLength(7));
    for (final font in bundledFonts) {
      final file = File(font.assetPath);
      expect(file.existsSync(), isTrue, reason: font.assetPath);
      expect(file.lengthSync(), greaterThan(10000), reason: font.assetPath);
      // TrueType magic 0x00010000.
      final head = file.openSync().readSync(4);
      expect(head, [0, 1, 0, 0], reason: font.assetPath);
    }
    for (final licence in const [
      'NotoSans-OFL.txt',
      'NotoSansGurmukhi-OFL.txt',
      'NotoSansDevanagari-OFL.txt',
      'BebasNeue-OFL.txt',
    ]) {
      final text = File('assets/fonts/licenses/$licence').readAsStringSync();
      expect(text, contains('SIL Open Font License'), reason: licence);
    }
    final manifest = File('assets/fonts/FONT_PACK.md').readAsStringSync();
    for (final font in bundledFonts) {
      expect(manifest, contains(font.fileName), reason: font.id);
    }
  });

  test('script detection: Gurmukhi > Devanagari > Latin', () {
    expect(detectTextScript('Hello'), 'latin');
    expect(detectTextScript('ਟੌਂਗਕੱਟ'), 'gurmukhi');
    expect(detectTextScript('TongCut ਟੌਂਗਕੱਟ'), 'gurmukhi');
    expect(detectTextScript('हिंदी'), 'devanagari');
    expect(detectTextScript('हिंदी ਪੰਜਾਬੀ'), 'gurmukhi');
  });

  test('fontForText: script, bold, explicit id, unknown id fallback', () {
    expect(fontForText('Hello').id, 'noto-sans');
    expect(fontForText('Hello', bold: true).id, 'noto-sans-bold');
    expect(fontForText('ਪੰਜਾਬੀ').id, 'noto-sans-gurmukhi');
    expect(fontForText('ਪੰਜਾਬੀ', bold: true).id, 'noto-sans-gurmukhi-bold');
    expect(fontForText('हिंदी').id, 'noto-sans-devanagari');
    expect(fontForText('TITLE', fontId: 'bebas-neue').id, 'bebas-neue');
    // Bebas has no bold cut: stays Bebas, never silently swaps family.
    expect(fontForText('TITLE', fontId: 'bebas-neue', bold: true).id,
        'bebas-neue');
    expect(fontForText('Hello', fontId: 'noto-sans', bold: true).id,
        'noto-sans-bold');
    expect(fontForText('ਪੰਜਾਬੀ', fontId: 'no-such-font').id,
        'noto-sans-gurmukhi');
  });

  test('installBundledFonts writes fonts + licences, returns paths',
      () async {
    final dir = await Directory.systemTemp.createTemp('tc-fonts-');
    addTearDown(() => dir.delete(recursive: true));
    final paths = await installBundledFonts(dir.path, bundle: FakeBundle());
    expect(paths.keys.toSet(), bundledFonts.map((f) => f.id).toSet());
    for (final font in bundledFonts) {
      expect(File(paths[font.id]!).existsSync(), isTrue, reason: font.id);
      expect(paths[font.id], endsWith(font.fileName));
    }
    expect(
      File('${dir.path}/licenses/NotoSansGurmukhi-OFL.txt').existsSync(),
      isTrue,
    );
    // Second install is a no-op rewrite-wise and still returns paths.
    final again = await installBundledFonts(dir.path, bundle: FakeBundle());
    expect(again, paths);
  });

  test('planner: Gurmukhi text clip gets bundled fontfile= drawtext', () {
    final now = DateTime.utc(2026, 12, 26);
    final project = core.Project(
      id: 'p1',
      name: 'fonts',
      canvas: core.CanvasSettings.vertical9x16(),
      timeline: core.Timeline(
        tracks: [
          core.Track(
            id: 'track-text',
            type: core.TrackType.text,
            name: 'Text',
            clips: [
              core.Clip(
                id: 'title-1',
                start: Duration.zero,
                duration: const Duration(seconds: 2),
                label: 'Title',
                text: 'ਟੌਂਗਕੱਟ',
                properties: const {'fontBold': true},
              ),
            ],
          ),
        ],
      ),
      createdAt: now,
      modifiedAt: now,
    );
    final plan = planExport(
      project: project,
      bin: const {},
      preset: presetForCanvas(project.canvas),
      tempOutputPath: '/tmp/x.mp4.part',
      bundledFontPaths: const {
        'noto-sans-gurmukhi-bold':
            '/data/files/fonts/NotoSansGurmukhi-Bold.ttf',
      },
    );
    final joined = plan.args.join(' ');
    expect(joined, contains('drawtext='));
    expect(
      joined,
      contains("fontfile='/data/files/fonts/NotoSansGurmukhi-Bold.ttf'"),
    );
    expect(plan.warnings.join(' '), isNot(contains('no bundled font')));
  });

  test('planner: without installed pack, warning stays honest', () {
    final now = DateTime.utc(2026, 12, 26);
    final project = core.Project(
      id: 'p2',
      name: 'fonts',
      canvas: core.CanvasSettings.vertical9x16(),
      timeline: core.Timeline(
        tracks: [
          core.Track(
            id: 'track-text',
            type: core.TrackType.text,
            name: 'Text',
            clips: [
              core.Clip(
                id: 'title-1',
                start: Duration.zero,
                duration: const Duration(seconds: 2),
                label: 'Title',
                text: 'Hello',
              ),
            ],
          ),
        ],
      ),
      createdAt: now,
      modifiedAt: now,
    );
    final plan = planExport(
      project: project,
      bin: const {},
      preset: presetForCanvas(project.canvas),
      tempOutputPath: '/tmp/x.mp4.part',
    );
    expect(plan.args.join(' '), contains('drawtext='));
    expect(plan.args.join(' '), isNot(contains('fontfile=')));
    expect(plan.warnings.join(' '), contains('no bundled font'));
  });
}
