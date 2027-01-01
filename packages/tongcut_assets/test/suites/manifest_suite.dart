/// Starter-pack manifest + on-disk asset verification.
///
/// Reads the real pack at ../../assets/starter (relative to this
/// package) and verifies every file's size and SHA-256 against the
/// licence manifest, plus format sanity per kind. This is the gate
/// that keeps an unrecorded or altered asset out of the pack.
library;

import 'dart:convert';
import 'dart:io';

import 'package:tongcut_assets/tongcut_assets.dart';

import '../harness.dart';

Directory _packDir() {
  for (final candidate in [
    '../../assets/starter',
    'assets/starter',
    '../assets/starter',
  ]) {
    final dir = Directory(candidate);
    if (File('${dir.path}/manifest.json').existsSync()) return dir;
  }
  throw StateError('assets/starter/manifest.json not found from $cwd');
}

String get cwd => Directory.current.path;

void registerManifestSuite(Harness h) {
  final pack = _packDir();
  final manifest = AssetPackManifest.parse(
    File('${pack.path}/manifest.json').readAsStringSync(),
  );

  h.test('manifest identity and exact counts', () {
    h.expectEq(manifest.packId, 'tongcut-starter');
    h.expectEq(manifest.version, '1.5.0');
    h.expectEq(manifest.assets.length, 480);
    h.expectEq(manifest.ofKind(AssetKind.template).length, 64);
    h.expectEq(manifest.ofKind(AssetKind.transition).length, 56);
    h.expectEq(manifest.ofKind(AssetKind.filter).length, 72);
    h.expectEq(manifest.ofKind(AssetKind.sticker).length, 128);
    h.expectEq(manifest.ofKind(AssetKind.music).length, 32);
    h.expectEq(manifest.ofKind(AssetKind.lut).length, 20);
    h.expectEq(manifest.ofKind(AssetKind.textStyle).length, 36);
    h.expectEq(manifest.ofKind(AssetKind.sfx).length, 72);
  });

  h.test('manifest validates with zero problems', () {
    h.expectListEq(manifest.validate(), const <String>[]);
  });

  h.test('every asset has a complete own licence record', () {
    for (final asset in manifest.assets) {
      final record = asset.licenceRecord;
      h.expectEq(record.licence, 'MIT', asset.id);
      h.expectTrue(record.source.contains('created in-house'), asset.id);
      h.expectTrue(record.redistributeInApp, asset.id);
      h.expectTrue(record.useInUserExports, asset.id);
      h.expectEq(record.expiry, 'perpetual', asset.id);
    }
  });

  h.test('every file on disk matches manifest size and sha256', () {
    for (final asset in manifest.assets) {
      final file = File('${pack.path}/${asset.file}');
      h.expectTrue(file.existsSync(), asset.file);
      final bytes = file.readAsBytesSync();
      h.expectEq(bytes.length, asset.bytes, asset.file);
      h.expectEq(sha256Hex(bytes), asset.sha256, asset.file);
    }
  });

  h.test('no unrecorded files hide in pack directories', () {
    final recorded = {for (final a in manifest.assets) a.file};
    for (final sub in [
      'stickers',
      'filters',
      'transitions',
      'templates',
      'music',
      'luts',
      'text-styles',
    ]) {
      for (final entity in Directory('${pack.path}/$sub').listSync()) {
        if (entity is File) {
          final rel = '$sub/${entity.uri.pathSegments.last}';
          h.expectTrue(recorded.contains(rel), rel);
        }
      }
    }
  });

  h.test('stickers are self-contained SVG (no external refs)', () {
    for (final asset in manifest.ofKind(AssetKind.sticker)) {
      if (!asset.file.endsWith('.svg')) continue;
      final svg = File('${pack.path}/${asset.file}').readAsStringSync();
      h.expectTrue(svg.startsWith('<svg '), asset.id);
      h.expectTrue(svg.contains('viewBox="0 0 240 240"'), asset.id);
      h.expectFalse(svg.contains('<image'), asset.id);
      h.expectFalse(svg.contains('href'), asset.id);
      h.expectFalse(svg.contains('url('), asset.id);
      // The only http string allowed is the SVG xmlns identifier.
      h.expectEq('http'.allMatches(svg).length, 1, asset.id);
    }
  });

  h.test('music loops are valid WAV with recorded shape', () {
    for (final asset in manifest.ofKind(AssetKind.music)) {
      final bytes = File('${pack.path}/${asset.file}').readAsBytesSync();
      h.expectEq(String.fromCharCodes(bytes.sublist(0, 4)), 'RIFF', asset.id);
      h.expectEq(String.fromCharCodes(bytes.sublist(8, 12)), 'WAVE', asset.id);
      h.expectEq(asset.meta['seconds'], 4.0, asset.id);
      h.expectEq(asset.meta['sampleRate'], 22050, asset.id);
      // 4s * 22050 Hz * 2 bytes mono + 44-byte header.
      h.expectEq(asset.bytes, 44 + 4 * 22050 * 2, asset.id);
    }
  });

  h.test('LUTs are 9^3 cube files', () {
    for (final asset in manifest.ofKind(AssetKind.lut)) {
      final lines = File('${pack.path}/${asset.file}')
          .readAsLinesSync()
          .where((line) => line.trim().isNotEmpty)
          .toList();
      h.expectTrue(lines.any((l) => l == 'LUT_3D_SIZE 9'), asset.id);
      final dataLines =
          lines.where((l) => RegExp(r'^[0-9]').hasMatch(l)).length;
      h.expectEq(dataLines, 729, asset.id);
    }
  });

  h.test('template/filter/transition cross-references resolve', () {
    final filterIds = {
      for (final a in manifest.ofKind(AssetKind.filter))
        a.id.replaceFirst('filter-', ''),
    };
    final transitionIds = {
      for (final a in manifest.ofKind(AssetKind.transition))
        a.id.replaceFirst('transition-', ''),
    };
    final textStyleIds = {
      for (final a in manifest.ofKind(AssetKind.textStyle))
        a.id.replaceFirst('text-style-', ''),
    };
    for (final asset in manifest.ofKind(AssetKind.template)) {
      final doc = jsonDecode(
        File('${pack.path}/${asset.file}').readAsStringSync(),
      ) as Map<String, Object?>;
      final template = TemplateDef.fromJson(doc);
      h.expectTrue(filterIds.contains(template.filterId), asset.id);
      if (template.textStyleId.isNotEmpty) {
        h.expectTrue(textStyleIds.contains(template.textStyleId), asset.id);
      }
      for (final slot in template.slots) {
        h.expectTrue(transitionIds.contains(slot.transitionIn), asset.id);
      }
      h.expectClose(
        template.totalDurationSeconds,
        (asset.meta['totalDurationSeconds'] as num).toDouble(),
        1e-9,
        asset.id,
      );
    }
  });

  h.test('all filter and transition files parse into presets', () {
    for (final asset in manifest.ofKind(AssetKind.filter)) {
      final doc = jsonDecode(
        File('${pack.path}/${asset.file}').readAsStringSync(),
      ) as Map<String, Object?>;
      final preset = FilterPreset.fromJson(doc);
      h.expectEq('filter-${preset.id}', asset.id);
      h.expectTrue(preset.ffmpegFilter().contains('colorbalance='), asset.id);
    }
    for (final asset in manifest.ofKind(AssetKind.transition)) {
      final doc = jsonDecode(
        File('${pack.path}/${asset.file}').readAsStringSync(),
      ) as Map<String, Object?>;
      final preset = TransitionPreset.fromJson(doc);
      h.expectEq('transition-${preset.id}', asset.id);
      h.expectTrue(
        preset.ffmpegFilter(offsetSeconds: 1).startsWith('xfade='),
        asset.id,
      );
    }
  });

  h.test('expansion word stickers and text styles parse + categories', () {
    var wordCount = 0;
    var punjabiWords = 0;
    for (final asset in manifest.ofKind(AssetKind.sticker)) {
      if (asset.meta['format'] != 'word') continue;
      wordCount++;
      final doc = jsonDecode(
        File('${pack.path}/${asset.file}').readAsStringSync(),
      ) as Map<String, Object?>;
      final sticker = WordSticker.fromJson(doc);
      h.expectEq('sticker-word-${sticker.id}', asset.id);
      h.expectTrue(sticker.content.isNotEmpty, asset.id);
      h.expectTrue(sticker.glyphVerifiedIn.endsWith('.ttf'), asset.id);
      if (sticker.category == 'punjabi') {
        punjabiWords++;
        h.expectEq(sticker.fontId, 'noto-sans-gurmukhi', asset.id);
      }
    }
    h.expectEq(wordCount, 48);
    h.expectEq(punjabiWords, 11);
    for (final asset in manifest.ofKind(AssetKind.textStyle)) {
      final doc = jsonDecode(
        File('${pack.path}/${asset.file}').readAsStringSync(),
      ) as Map<String, Object?>;
      final style = TextStylePreset.fromJson(doc);
      h.expectEq('text-style-${style.id}', asset.id);
      h.expectTrue(style.sampleText.isNotEmpty, asset.id);
    }
    // Expansion licence records name the expansion, K4 records stay.
    final expansion = manifest.byId('template-punjabi-wedding-reel-9x16')!;
    h.expectEq(expansion.licenceRecord.addedBy, 'TongCut asset-pack expansion');
    h.expectEq(expansion.licenceRecord.date, '2026-12-27');
    final k4 = manifest.byId('template-reel-quick-9x16')!;
    h.expectEq(k4.licenceRecord.addedBy, 'TongCut worker K4');
  });

  h.test('validator catches licence and identity problems', () {
    final good = manifest.assets.first;
    PackAsset variant({
      String? id,
      String? file,
      LicenceRecord? licence,
    }) {
      return PackAsset(
        id: id ?? good.id,
        kind: good.kind,
        name: good.name,
        file: file ?? good.file,
        sha256: good.sha256,
        bytes: good.bytes,
        meta: good.meta,
        licenceRecord: licence ?? good.licenceRecord,
      );
    }

    AssetPackManifest packOf(List<PackAsset> assets) => AssetPackManifest(
          packId: 'x',
          version: '1',
          created: '2026-12-26',
          generator: 'g',
          origin: 'o',
          declaredCounts: {
            for (final kind in AssetKind.values)
              kind.name: assets.where((a) => a.kind == kind).length,
          },
          declaredTotal: assets.length,
          assets: assets,
        );

    final unknownLicence = LicenceRecord.fromJson(const {
      'creator': 'UNKNOWN',
      'source': 'found online',
      'licence': 'UNKNOWN',
      'licenceText': '',
      'redistributeInApp': false,
      'useInUserExports': false,
      'attribution': 'UNKNOWN',
      'commercialUse': false,
      'expiry': 'UNKNOWN',
      'addedBy': '',
      'date': 'not-a-date',
    });
    final problems = packOf([
      variant(licence: unknownLicence),
      variant(file: '../escape.svg'),
    ]).validate();
    // Duplicate id + unsafe path + every licence problem reported.
    h.expectTrue(problems.length >= 8, problems.join('; '));
    h.expectTrue(problems.any((p) => p.contains('duplicate asset id')));
    h.expectTrue(problems.any((p) => p.contains('unsafe file path')));
    h.expectTrue(problems.any((p) => p.contains('UNKNOWN')));
  });

  h.test('sha256 known vectors', () {
    h.expectEq(
      sha256Hex(const []),
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
    );
    h.expectEq(
      sha256Hex('abc'.codeUnits),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    h.expectEq(
      sha256Hex(List.filled(1000000, 0x61)),
      'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0',
    );
  });
}
