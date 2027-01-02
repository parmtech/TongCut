import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/animated_sticker.dart';
import 'package:tongcut/editor/colour_grade.dart';
import 'package:tongcut/editor/motion_edit.dart';
import 'package:tongcut/editor/music_library.dart';
import 'package:tongcut/editor/sfx_library.dart';
import 'package:tongcut/editor/svg_sticker.dart';
import 'package:tongcut/home/library_packs.dart';
import 'package:tongcut/home/template_catalog.dart';
import 'package:tongcut/l10n/app_locale.dart';
import 'package:tongcut/screens/settings_screen.dart';
import 'package:tongcut/settings/app_settings.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_colour/tongcut_colour.dart' as colour;

/// Slice 16 + D + G: library content depth (pack 1.7.0) + downloadable
/// library-pack import. Counts are exact before/after; every new
/// category is spot-checked through the same apply path preview
/// and export use. Device rendering/export: NOT RUN here.
assets.LicenceRecord _licence() => const assets.LicenceRecord(
  creator: 'Test Pack Author',
  source: 'created in-house for TongCut tests',
  licence: 'MIT',
  licenceText: 'LICENSE (repository root)',
  redistributeInApp: true,
  useInUserExports: true,
  attribution: 'none',
  commercialUse: true,
  expiry: 'perpetual',
  addedBy: 'library pack test',
  date: '2026-12-29',
);

({assets.PackAsset asset, Uint8List bytes}) _entry(
  String id,
  assets.AssetKind kind,
  String name,
  String file,
  List<int> bytes, {
  Map<String, Object?> meta = const {},
}) {
  final data = Uint8List.fromList(bytes);
  return (
    asset: assets.PackAsset(
      id: id,
      kind: kind,
      name: name,
      file: file,
      sha256: assets.sha256Hex(data),
      bytes: data.length,
      meta: meta,
      licenceRecord: _licence(),
    ),
    bytes: data,
  );
}

Uint8List _json(Map<String, Object?> doc) => utf8.encode(jsonEncode(doc));

/// One asset of every kind, all declarative, referencing each
/// other (template -> pack filter/transition/text style).
Future<Uint8List> _samplePack({
  String version = '1.0.0',
  double saturation = 1.4,
}) async {
  final musicBytes = File('assets/starter/music/matte-morning.wav')
      .readAsBytesSync();
  final sfxBytes = File('assets/starter/sfx/ding.wav').readAsBytesSync();
  final animDoc = jsonDecode(
    File('assets/starter/stickers/anim-pulse-star.json').readAsStringSync(),
  ) as Map<String, Object?>;
  animDoc['id'] = 'pack-star';
  animDoc['name'] = 'Pack Star';
  final entries = [
    _entry(
      'filter-pack-look',
      assets.AssetKind.filter,
      'Pack Look',
      'filters/pack-look.json',
      _json({
        'id': 'pack-look',
        'kind': 'filter',
        'name': 'Pack Look',
        'category': 'travel',
        'params': {
          'redShift': 0.05,
          'greenShift': 0.0,
          'blueShift': -0.05,
          'hueDegrees': 0,
          'saturation': saturation,
          'gamma': 1.05,
        },
      }),
    ),
    _entry(
      'transition-pack-wipe',
      assets.AssetKind.transition,
      'Pack Wipe',
      'transitions/pack-wipe.json',
      _json({
        'id': 'pack-wipe',
        'kind': 'transition',
        'name': 'Pack Wipe',
        'category': 'wipe',
        'xfade': 'wipeleft',
        'defaultDurationSeconds': 0.5,
        'easing': 'easeOut',
      }),
    ),
    _entry(
      'text-style-pack-title',
      assets.AssetKind.textStyle,
      'Pack Title',
      'text-styles/pack-title.json',
      _json({
        'id': 'pack-title',
        'kind': 'textStyle',
        'name': 'Pack Title',
        'category': 'general',
        'fontId': 'bebas-neue',
        'bold': false,
        'box': true,
        'sizeFraction': 0.08,
        'x': 0.05,
        'y': 0.08,
        'color': '#E8E277',
        'sampleText': 'PACK TITLE',
      }),
    ),
    _entry(
      'template-pack-trip-9x16',
      assets.AssetKind.template,
      'Pack Trip',
      'templates/pack-trip-9x16.json',
      _json({
        'id': 'pack-trip-9x16',
        'kind': 'template',
        'name': 'Pack Trip',
        'category': 'travel',
        'canvas': '9:16',
        'filterId': 'pack-look',
        'textStyleId': 'pack-title',
        'textSlots': ['title'],
        'slots': [
          {
            'index': 0,
            'durationSeconds': 2.5,
            'transitionIn': 'pack-wipe',
            'media': 'user-slot',
          },
        ],
        'totalDurationSeconds': 2.5,
      }),
    ),
    _entry(
      'sticker-word-pack-hello',
      assets.AssetKind.sticker,
      'Pack Hello',
      'stickers/word-pack-hello.json',
      _json({
        'id': 'pack-hello',
        'kind': 'sticker',
        'name': 'Pack Hello',
        'category': 'general',
        'format': 'word',
        'content': 'PACK HELLO',
        'fontId': 'bebas-neue',
        'glyphVerifiedIn': 'BebasNeue-Regular.ttf',
      }),
      meta: const {'format': 'word', 'category': 'general'},
    ),
    _entry(
      'sticker-pack-badge',
      assets.AssetKind.sticker,
      'Pack Badge',
      'stickers/pack-badge.svg',
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 240" '
        'width="240" height="240"><circle cx="120" cy="110" r="84" '
        'fill="#E8E277"/></svg>\n',
      ),
      meta: const {'format': 'svg'},
    ),
    _entry(
      'sticker-anim-pack-star',
      assets.AssetKind.sticker,
      'Pack Star',
      'stickers/anim-pack-star.json',
      _json(animDoc),
      meta: const {'format': 'animated', 'category': 'celebration'},
    ),
    _entry(
      'music-pack-loop',
      assets.AssetKind.music,
      'Pack Loop',
      'music/pack-loop.wav',
      musicBytes,
      meta: const {
        'bpm': 96,
        'seconds': 4.0,
        'sampleRate': 22050,
        'channels': 1,
        'format': 'wav',
        'mood': 'calm',
        'category': 'calm',
      },
    ),
    _entry(
      'sfx-pack-ding',
      assets.AssetKind.sfx,
      'Pack Ding',
      'sfx/pack-ding.wav',
      sfxBytes,
      meta: const {
        'category': 'ui',
        'seconds': 0.8,
        'sampleRate': 22050,
        'channels': 1,
        'format': 'wav',
      },
    ),
    _entry(
      'lut-pack-look',
      assets.AssetKind.lut,
      'Pack Look LUT',
      'luts/lut-pack-look.cube',
      File('assets/starter/luts/lut-cool.cube').readAsBytesSync(),
      meta: const {'size': 9, 'format': 'cube'},
    ),
  ];
  return encodeLibraryPack(
    packId: 'sample-pack',
    name: 'Sample Pack',
    version: version,
    entries: entries,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('library depth counts + spot wiring (pack 1.7.0)', () {
    test('exact counts per category', () async {
      final manifest = await loadStarterManifest();
      expect(manifest.version, '1.7.0');
      expect(manifest.assets, hasLength(1014));
      expect(manifest.ofKind(assets.AssetKind.music), hasLength(144));
      expect(manifest.ofKind(assets.AssetKind.sfx), hasLength(72));
      expect(manifest.ofKind(assets.AssetKind.filter), hasLength(160));
      expect(manifest.ofKind(assets.AssetKind.transition), hasLength(190));
      expect(manifest.ofKind(assets.AssetKind.sticker), hasLength(176));
      expect(manifest.ofKind(assets.AssetKind.textStyle), hasLength(84));
      expect(manifest.ofKind(assets.AssetKind.lut), hasLength(20));
      expect(manifest.ofKind(assets.AssetKind.template), hasLength(168));
      expect(await loadLibraryLuts(), hasLength(20));
      expect(await loadStarterStickerShapeIds(), hasLength(108));
    });

    test('new filter/transition/template/style apply paths', () async {
      final filters = await loadStarterFilters();
      final alpine = filters.firstWhere((f) => f.id == 'alpine-clear');
      expect(gradeForPackFilter(alpine).isIdentity, isFalse);
      expect(alpine.ffmpegFilter(), contains('colorbalance='));
      final transitions = await loadStarterTransitions();
      final slice = transitions.firstWhere((t) => t.id == 'slice-left');
      expect(slice.xfade, 'hlslice');
      expect(
        slice.ffmpegFilter(offsetSeconds: 1),
        startsWith('xfade=transition=hlslice:'),
      );
      expect(packTransitionInstance(slice).xfadeName, 'hlslice');
      final templates = await loadStarterTemplates();
      final trip = templates.firstWhere((t) => t.id == 'travel-diary-9x16');
      final project = projectFromTemplate(
        trip,
        id: 'trip-1',
        now: DateTime.utc(2026, 12, 29),
      );
      expect(project.timeline.tracks.first.clips, hasLength(3));
      expect(
        project.timeline.tracks.first.clips.first.properties['filterId'],
        'alpine-clear',
      );
      final styles = await loadStarterTextStyles();
      expect(
        styles.firstWhere((s) => s.id == 'travel-title').fontId,
        'bebas-neue',
      );
      final words = await loadStarterWordStickers();
      expect(
        words.firstWhere((w) => w.id == 'good-morning').content,
        'GOOD MORNING',
      );
    });

    test('new shapes parse, new LUTs parse + install', () async {
      for (final id in await loadStarterStickerShapeIds()) {
        final art = parseSvgSticker(await loadSvgSticker(id));
        expect(art.shapes, isNotEmpty, reason: id);
      }
      final dir = await Directory.systemTemp.createTemp('tc-luts-');
      addTearDown(() => dir.delete(recursive: true));
      for (final lut in await loadLibraryLuts()) {
        final installed = await installBundledLut(lut, lutsDirectory: dir);
        expect(installed.lut.size, 9, reason: lut.id);
        expect(
          colour.CubeLut.parse(File(installed.path).readAsStringSync()).size,
          9,
        );
      }
    });

    test('new music mood/beat metadata + verified install', () async {
      final tracks = await loadBundledMusic();
      expect(tracks, hasLength(144));
      final run = tracks.firstWhere((t) => t.id == 'music-sunrise-run');
      expect(run.mood, 'energetic');
      expect(run.bpm, 132);
      expect(run.beatsPerBar, 4);
      expect(run.beatIntervalSeconds, closeTo(60 / 132, 0.001));
      final dir = await Directory.systemTemp.createTemp('tc-music-');
      addTearDown(() => dir.delete(recursive: true));
      final installed = await installBundledMusic(run, musicDirectory: dir);
      expect(File(installed.path).lengthSync(), run.bytes);
      final effects = await loadBundledSfx();
      expect(effects, hasLength(72));
      final boom = effects.firstWhere((e) => e.id == 'sfx-boom-deep');
      final sfxDir = await Directory.systemTemp.createTemp('tc-sfx-');
      addTearDown(() => sfxDir.delete(recursive: true));
      final installedSfx = await installBundledSfx(boom, sfxDirectory: sfxDir);
      expect(File(installedSfx.path).lengthSync(), boom.bytes);
    });
  });

  group('downloadable pack import (local file, fail-closed)', () {
    late Directory root;
    late LibraryPackStore store;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('tc-packs-');
      store = LibraryPackStore(Directory('${root.path}/library-packs'));
    });
    tearDown(() => root.delete(recursive: true));

    Future<File> writePack(Uint8List bytes, [String name = 'pack.json']) async {
      final file = File('${root.path}/$name');
      await file.writeAsBytes(bytes);
      return file;
    }

    test('import merges into every catalogue; uninstall removes', () async {
      final file = await writePack(await _samplePack());
      final pack = await store.importPackFile(file.path);
      expect(pack.packId, 'sample-pack');
      expect(pack.assets, hasLength(10));
      expect((await store.listInstalled()).single.version, '1.0.0');

      expect(
        (await loadLibraryTemplates(store: store)).map((t) => t.id),
        contains('pack-trip-9x16'),
      );
      expect(
        (await loadLibraryFilters(store: store)).map((f) => f.id),
        contains('pack-look'),
      );
      expect(
        (await loadLibraryTransitions(store: store)).map((t) => t.id),
        contains('pack-wipe'),
      );
      expect(
        (await loadLibraryWordStickers(store: store)).map((w) => w.id),
        contains('pack-hello'),
      );
      expect(
        (await loadLibraryTextStyles(store: store)).map((s) => s.id),
        contains('pack-title'),
      );
      final music = await loadLibraryMusic(store: store);
      final packLoop = music.firstWhere((t) => t.id == 'music-pack-loop');
      expect(packLoop.sourcePath, isNotNull);
      final musicDir = Directory('${root.path}/music');
      final installedMusic = await installBundledMusic(
        packLoop,
        musicDirectory: musicDir,
      );
      expect(File(installedMusic.path).existsSync(), isTrue);
      expect(
        (await loadLibrarySfx(store: store)).map((e) => e.id),
        contains('sfx-pack-ding'),
      );
      final luts = await loadLibraryLuts(store: store);
      final packLut = luts.firstWhere((l) => l.id == 'pack-look');
      final installedLut = await installBundledLut(
        packLut,
        lutsDirectory: Directory('${root.path}/luts'),
      );
      expect(installedLut.lut.size, 9);
      expect(
        await loadLibraryShapeStickerIds(store: store),
        contains('pack-badge'),
      );
      final svg = await loadSvgSticker('pack-badge', packsRoot: store.root);
      expect(parseSvgSticker(svg).shapes, isNotEmpty);
      expect(
        (await loadLibraryAnimatedStickers(store: store)).map((s) => s.id),
        contains('pack-star'),
      );
      final anim = await loadAnimatedSticker(
        'pack-star',
        packsRoot: store.root,
      );
      expect(anim.name, 'Pack Star');

      await store.uninstall('sample-pack');
      expect(await store.listInstalled(), isEmpty);
      expect(
        (await loadLibraryFilters(store: store)).map((f) => f.id),
        isNot(contains('pack-look')),
      );
      await expectLater(
        store.uninstall('sample-pack'),
        throwsA(isA<LibraryPackException>()),
      );
    });

    test('version rules: idempotent, conflict, downgrade, upgrade', () async {
      final v1 = await writePack(await _samplePack(), 'v1.json');
      await store.importPackFile(v1.path);
      // Identical re-import is a no-op.
      final again = await store.importPackFile(v1.path);
      expect(again.version, '1.0.0');
      // Same version, different content: conflict refused.
      final conflict = await writePack(
        await _samplePack(saturation: 1.9),
        'conflict.json',
      );
      await expectLater(
        store.importPackFile(conflict.path),
        throwsA(
          predicate(
            (e) => '$e'.contains('version conflict'),
            'names the conflict',
          ),
        ),
      );
      final older = await writePack(
        await _samplePack(version: '0.9.0'),
        'older.json',
      );
      await expectLater(
        store.importPackFile(older.path),
        throwsA(predicate((e) => '$e'.contains('downgrade refused'))),
      );
      final newer = await writePack(
        await _samplePack(version: '1.1.0', saturation: 1.9),
        'newer.json',
      );
      final upgraded = await store.importPackFile(newer.path);
      expect(upgraded.version, '1.1.0');
      final filters = await loadLibraryFilters(store: store);
      expect(filters.firstWhere((f) => f.id == 'pack-look').saturation, 1.9);
    });

    test('fail-closed refusals name the asset; nothing installed', () async {
      Future<void> refuse(Uint8List bytes, String needle, String name) async {
        final file = await writePack(bytes, name);
        await expectLater(
          store.importPackFile(file.path),
          throwsA(predicate((e) => '$e'.contains(needle), 'contains $needle')),
        );
        expect(await store.listInstalled(), isEmpty, reason: name);
      }

      final good = await _samplePack();
      Map<String, Object?> decode(Uint8List b) =>
          jsonDecode(utf8.decode(b)) as Map<String, Object?>;
      Uint8List encode(Map<String, Object?> d) => utf8.encode(jsonEncode(d));

      // Hash mismatch.
      final tampered = decode(good);
      final tamperedAssets = tampered['assets'] as List<Object?>;
      final first = (tamperedAssets.first as Map).cast<String, Object?>();
      final data = base64Decode(first['dataBase64'] as String);
      data[10] ^= 0xff;
      first['dataBase64'] = base64Encode(data);
      await refuse(encode(tampered), 'SHA-256 mismatch', 'hash.json');

      // Unknown asset kind.
      final unknown = decode(good);
      ((unknown['assets'] as List).first as Map)['kind'] = 'videoEffect';
      await refuse(encode(unknown), 'Unknown asset kind', 'kind.json');

      // Path traversal.
      final traversal = decode(good);
      ((traversal['assets'] as List).first as Map)['file'] =
          '../filters/pack-look.json';
      await refuse(encode(traversal), 'path traversal', 'traversal.json');

      // Oversize declared asset.
      final oversize = decode(good);
      ((oversize['assets'] as List).first as Map)['bytes'] =
          kLibraryPackMaxAssetBytes + 1;
      await refuse(encode(oversize), 'outside', 'oversize.json');

      // Script/code key in meta.
      final scripted = decode(good);
      (((scripted['assets'] as List).first as Map)['meta'] as Map)['script'] =
          'run()';
      await refuse(encode(scripted), 'not allowed', 'script.json');

      // Incomplete licence record.
      final unlicensed = decode(good);
      (((unlicensed['assets'] as List).first as Map)['licenceRecord']
              as Map)['licence'] =
          'UNKNOWN';
      await refuse(
        encode(unlicensed),
        'licence record incomplete',
        'licence.json',
      );

      // Bundled id collision (shadowing refused).
      final shadow = encodeLibraryPack(
        packId: 'shadow-pack',
        name: 'Shadow',
        version: '1.0.0',
        entries: [
          _entry(
            'filter-matte-lemon',
            assets.AssetKind.filter,
            'Shadow',
            'filters/matte-lemon.json',
            _json({
              'id': 'matte-lemon',
              'kind': 'filter',
              'name': 'Shadow',
              'params': {'saturation': 1.2},
            }),
          ),
        ],
      );
      await refuse(shadow, 'already exists in the bundled pack', 'shadow.json');
    });

    test('licenceRecords table pack imports; unknown licenceRef '
        'refused; old inline pack still imports', () async {
      Map<String, Object?> decode(Uint8List b) =>
          jsonDecode(utf8.decode(b)) as Map<String, Object?>;
      Uint8List encode(Map<String, Object?> d) => utf8.encode(jsonEncode(d));

      // Old encoding: inline licenceRecord per asset (what
      // encodeLibraryPack writes and pre-fix packs carry).
      final inline = await _samplePack();
      final inlineDoc = decode(inline);
      expect(inlineDoc.containsKey('licenceRecords'), isFalse);
      expect(
        ((inlineDoc['assets']! as List).first as Map).containsKey(
          'licenceRecord',
        ),
        isTrue,
      );

      // New encoding: same pack, records deduplicated into a
      // shared table (all sample assets share one record) and
      // referenced by licenceRef, like the starter manifest.
      final tableDoc = decode(inline);
      final table = <Object?>[];
      for (final raw in tableDoc['assets']! as List) {
        final entry = (raw as Map).cast<String, Object?>();
        final record = entry.remove('licenceRecord');
        var ref = table.indexWhere((r) => jsonEncode(r) == jsonEncode(record));
        if (ref < 0) {
          table.add(record);
          ref = table.length - 1;
        }
        entry['licenceRef'] = ref;
      }
      tableDoc['licenceRecords'] = table;
      expect(table, hasLength(1));

      // Parse level: every licenceRef resolves to the table record.
      final parsed = parseLibraryPack(
        encode(tableDoc),
        bundledFilterIds: const {},
        bundledTransitionIds: const {},
        bundledTextStyleIds: const {},
      );
      expect(parsed.assets, hasLength(10));
      for (final asset in parsed.assets) {
        expect(asset.licenceRef, 0, reason: asset.id);
        expect(asset.licenceRecord.licence, 'MIT', reason: asset.id);
        expect(
          asset.licenceRecord.problems(asset.id),
          isEmpty,
          reason: asset.id,
        );
      }

      final pack = await store.importPackFile(
        (await writePack(encode(tableDoc), 'table.json')).path,
      );
      expect(pack.assets, hasLength(10));
      for (final asset in pack.assets) {
        expect(asset.licenceRecord.licence, 'MIT', reason: asset.id);
        expect(
          asset.licenceRecord.problems(asset.id),
          isEmpty,
          reason: asset.id,
        );
      }
      // Installed pack.json is written inline (older builds can
      // re-read it), so installed assets carry no licenceRef.
      expect(pack.assets.every((a) => a.licenceRef == null), isTrue);
      expect(await store.listInstalled(), hasLength(1));
      await store.uninstall(pack.packId);
      expect(await store.listInstalled(), isEmpty);

      // Old inline pack imports into the same store unchanged.
      final oldPack = await store.importPackFile(
        (await writePack(inline, 'inline.json')).path,
      );
      expect(oldPack.assets, hasLength(10));
      expect(oldPack.assets.every((a) => a.licenceRef == null), isTrue);
      await store.uninstall(oldPack.packId);

      // Unknown licenceRef: refused by name, nothing installed.
      final unknownRef = decode(encode(tableDoc));
      ((unknownRef['assets']! as List).first as Map)['licenceRef'] = 7;
      await expectLater(
        store.importPackFile(
          (await writePack(encode(unknownRef), 'badref.json')).path,
        ),
        throwsA(
          predicate(
            (e) => '$e'.contains('unknown licenceRef 7'),
            'names the unknown licenceRef',
          ),
        ),
      );
      expect(await store.listInstalled(), isEmpty);

      // Both inline and by reference: ambiguous, refused.
      final both = decode(encode(tableDoc));
      ((both['assets']! as List).first as Map)['licenceRecord'] = table.single;
      await expectLater(
        store.importPackFile((await writePack(encode(both), 'both.json')).path),
        throwsA(
          predicate(
            (e) => '$e'.contains('both inline'),
            'names the ambiguous licence',
          ),
        ),
      );
      expect(await store.listInstalled(), isEmpty);
    });

    testWidgets('settings: import by path, list, uninstall', (tester) async {
      final file = await tester.runAsync(
        () async => writePack(await _samplePack()),
      );
      final locale = AppLocaleController();
      final settings = AppSettingsController();
      addTearDown(locale.dispose);
      addTearDown(settings.dispose);
      Future<void> settleIo() async {
        for (var i = 0; i < 30; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
        }
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: SettingsScreen(
            localeController: locale,
            settingsController: settings,
            libraryPackStore: store,
          ),
        ),
      );
      await settleIo();
      await tester.scrollUntilVisible(
        find.byKey(const Key('settings-pack-path')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      expect(find.byKey(const Key('settings-bundled-library')), findsOneWidget);
      expect(find.textContaining('1014 own assets'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('settings-pack-path')),
        file!.path,
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.scrollUntilVisible(
        find.byKey(const Key('settings-pack-import')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      // Real file IO must start in the real-async zone.
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('settings-pack-import')));
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await settleIo();
      final installedNow = await tester.runAsync(store.listInstalled);
      expect(installedNow, hasLength(1), reason: 'import tap installed');
      await tester.scrollUntilVisible(
        find.byKey(const Key('settings-pack-note')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      expect(
        find.byKey(const Key('settings-pack-sample-pack')),
        findsOneWidget,
      );
      expect(find.textContaining('installed (10 assets)'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const Key('settings-pack-uninstall-sample-pack')),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const Key('settings-pack-uninstall-sample-pack')),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(
          find.byKey(const Key('settings-pack-uninstall-confirm-sample-pack')),
        );
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await settleIo();
      expect(find.byKey(const Key('settings-pack-empty')), findsOneWidget);
      final installed = await tester.runAsync(store.listInstalled);
      expect(installed, isEmpty);
    });
  });

  group('pack import scale + templates search (slice D)', () {
    test('1,500-asset pack imports, merges and searches', () async {
      final root = await Directory.systemTemp.createTemp('tc-bigpack-');
      addTearDown(() => root.delete(recursive: true));
      final store = LibraryPackStore(Directory('${root.path}/library-packs'));
      // 1,500 own test templates referencing bundled filter/
      // transition/style ids (manifest-derived bundled sets).
      final entries = [
        for (var i = 0; i < 1500; i++)
          _entry(
            'template-scale-$i-9x16',
            assets.AssetKind.template,
            'Scale Template $i',
            'templates/scale-$i-9x16.json',
            _json({
              'id': 'scale-$i-9x16',
              'kind': 'template',
              'name': 'Scale Template $i',
              'category': i.isEven ? 'travel' : 'kids',
              'canvas': '9:16',
              'filterId': 'kids-bright',
              'textStyleId': 'kids-title',
              'textSlots': ['title'],
              'tags': ['scale', 'batch${i % 10}'],
              'slots': [
                {
                  'index': 0,
                  'durationSeconds': 2.0,
                  'transitionIn': 'fade-quick',
                  'media': 'user-slot',
                },
              ],
              'totalDurationSeconds': 2.0,
            }),
            meta: const {'category': 'travel', 'canvas': '9:16'},
          ),
      ];
      final bytes = encodeLibraryPack(
        packId: 'scale-pack',
        name: 'Scale Pack',
        version: '1.0.0',
        entries: entries,
      );
      final file = File('${root.path}/scale.tongcut-pack.json');
      await file.writeAsBytes(bytes);
      final watch = Stopwatch()..start();
      final pack = await store.importPackFile(file.path);
      // ignore: avoid_print
      print(
        'scale pack: 1500 assets, ${bytes.length} bytes, '
        'import ${watch.elapsedMilliseconds}ms',
      );
      expect(pack.assets, hasLength(1500));
      final templates = await loadLibraryTemplates(store: store);
      expect(templates, hasLength(168 + 1500));
      final index = assets.LibraryIndex([
        for (final t in templates)
          assets.LibraryEntry(
            id: t.id,
            kind: 'template',
            name: t.name,
            category: t.category,
            tags: t.tags,
            canvas: t.canvas,
          ),
      ]);
      expect(index.query(text: 'scale template 1499').total, 1);
      expect(index.query(tags: {'batch3'}).total, 150);
      expect(index.facets(text: 'scale').categories['kids'], 750);
      await store.uninstall('scale-pack');
      expect(await loadLibraryTemplates(store: store), hasLength(168));
    });

    test('over-cap pack refused by count before content work', () {
      expect(kLibraryPackMaxAssets, 10000);
      final entries = [
        for (var i = 0; i < kLibraryPackMaxAssets + 1; i++)
          _entry(
            'filter-over-$i',
            assets.AssetKind.filter,
            'Over $i',
            'filters/over-$i.json',
            _json({'id': 'over-$i'}),
          ),
      ];
      final bytes = encodeLibraryPack(
        packId: 'over-pack',
        name: 'Over Pack',
        version: '1.0.0',
        entries: entries,
      );
      expect(
        () => parseLibraryPack(
          bytes,
          bundledFilterIds: const {},
          bundledTransitionIds: const {},
          bundledTextStyleIds: const {},
        ),
        throwsA(
          isA<LibraryPackException>().having(
            (e) => e.message,
            'message',
            contains('over the 10000 limit'),
          ),
        ),
      );
    });
  });

  group('library scale parameterised + share code (slice J)', () {
    test('parameterised bundled loop installs synthesised WAV', () async {
      final tracks = await loadBundledMusic();
      final parameterised = tracks.where((t) => t.isParameterised).toList();
      expect(parameterised, hasLength(96));
      expect(tracks.where((t) => !t.isParameterised), hasLength(48));
      final track = parameterised.firstWhere(
        (t) => t.id == 'music-sunrise-pop-c',
      );
      expect(track.mood, 'energetic');
      expect(track.bytes, lessThan(1024));
      expect(track.installedBytes, 44 + 4 * 22050 * 2);
      expect(track.installedFileName, 'sunrise-pop-c.wav');
      final dir = await Directory.systemTemp.createTemp('tc-j-music-');
      addTearDown(() => dir.delete(recursive: true));
      final installed = await installBundledMusic(track, musicDirectory: dir);
      expect(installed.path, endsWith('sunrise-pop-c.wav'));
      final wav = File(installed.path).readAsBytesSync();
      expect(wav.length, track.installedBytes);
      verifyMusicWav(track, wav);
      // Non-silent: peak sample clearly audible.
      final view = ByteData.sublistView(wav);
      var peak = 0;
      for (var i = 44; i + 1 < wav.length; i += 2) {
        final sample = view.getInt16(i, Endian.little).abs();
        if (sample > peak) peak = sample;
      }
      expect(peak, greaterThan(4000));
      final probed = probedMusicAsset(
        track,
        id: 'probe-1',
        path: installed.path,
      );
      expect(probed.probe.sizeBytes, track.installedBytes);
    });

    Map<String, Object?> loopDoc({int bpm = 118}) => {
      'id': 'pack-loop',
      'kind': 'music',
      'name': 'Pack Loop',
      'format': 'parameterised',
      'synthVersion': 1,
      'bpm': bpm,
      'mood': 'calm',
      'seconds': 4.0,
      'sampleRate': 22050,
      'channels': 1,
      'chordsMidi': [
        [57, 60, 64],
        [53, 57, 60],
        [48, 52, 55],
        [55, 59, 62],
      ],
      'beatsPerBar': 4,
      'firstBeatOffsetSeconds': 0.0,
      'tags': ['calm', 'parameterised'],
    };

    Uint8List parameterisedPack({int metaBpm = 118}) => encodeLibraryPack(
      packId: 'loop-pack',
      name: 'Loop Pack',
      version: '1.0.0',
      entries: [
        _entry(
          'music-pack-loop',
          assets.AssetKind.music,
          'Pack Loop',
          'music/pack-loop.json',
          _json(loopDoc()),
          meta: {
            'format': 'parameterised',
            'synthVersion': 1,
            'bpm': metaBpm,
            'mood': 'calm',
            'seconds': 4.0,
            'sampleRate': 22050,
            'channels': 1,
            'chordsMidi': [
              [57, 60, 64],
              [53, 57, 60],
              [48, 52, 55],
              [55, 59, 62],
            ],
            'beatsPerBar': 4,
            'beatIntervalSeconds': 60.0 / metaBpm,
            'firstBeatOffsetSeconds': 0.0,
            'tags': ['calm', 'parameterised'],
          },
        ),
      ],
    );

    test('parameterised pack imports, merges, installs, uninstalls', () async {
      final root = await Directory.systemTemp.createTemp('tc-j-pack-');
      addTearDown(() => root.delete(recursive: true));
      final store = LibraryPackStore(Directory('${root.path}/library-packs'));
      final pack = await store.importPackBytes(parameterisedPack());
      expect(pack.assets, hasLength(1));
      final tracks = await loadLibraryMusic(store: store);
      expect(tracks, hasLength(145));
      final track = tracks.firstWhere((t) => t.id == 'music-pack-loop');
      expect(track.isParameterised, isTrue);
      final dir = await Directory.systemTemp.createTemp('tc-j-pack-music-');
      addTearDown(() => dir.delete(recursive: true));
      final installed = await installBundledMusic(track, musicDirectory: dir);
      expect(File(installed.path).lengthSync(), track.installedBytes);
      await store.uninstall('loop-pack');
      expect(await loadLibraryMusic(store: store), hasLength(144));
    });

    test('definition/manifest mismatch pack refused by name', () async {
      final root = await Directory.systemTemp.createTemp('tc-j-bad-');
      addTearDown(() => root.delete(recursive: true));
      final store = LibraryPackStore(Directory('${root.path}/library-packs'));
      await expectLater(
        store.importPackBytes(parameterisedPack(metaBpm: 90)),
        throwsA(
          isA<LibraryPackException>().having(
            (e) => e.message,
            'message',
            contains('definition/manifest mismatch'),
          ),
        ),
      );
      expect(await store.listInstalled(), isEmpty);
    });

    test('share code round-trips; tamper/incomplete/mixed refused', () async {
      final root = await Directory.systemTemp.createTemp('tc-j-qr-');
      addTearDown(() => root.delete(recursive: true));
      final store = LibraryPackStore(Directory('${root.path}/library-packs'));
      final bytes = parameterisedPack();
      final lines = encodeLibraryPackQr(bytes);
      expect(lines.length, greaterThan(1));
      for (final line in lines) {
        expect(line, startsWith('TONGCUT-PACK-QR/1 '));
      }
      // Any order + blank lines + identical duplicate tolerated.
      final shuffled = [...lines.reversed, '', lines.first];
      expect(decodeLibraryPackQr(shuffled), bytes);
      final pack = await store.importPackShareCode(lines.join('\n'));
      expect(pack.packId, 'loop-pack');
      // Export back to a code and re-import into a fresh store.
      final exported = await store.exportPackShareCode('loop-pack');
      final store2 = LibraryPackStore(Directory('${root.path}/packs2'));
      final pack2 = await store2.importPackShareCode(exported.join('\n'));
      expect(pack2.assets.single.id, 'music-pack-loop');

      void refuses(List<String> code, String needle) {
        expect(
          () => decodeLibraryPackQr(code),
          throwsA(
            isA<LibraryPackException>().having(
              (e) => e.message,
              'message',
              contains(needle),
            ),
          ),
          reason: needle,
        );
      }

      refuses(lines.sublist(1), 'incomplete');
      final tampered = [...lines];
      final last = tampered.last;
      tampered[tampered.length - 1] =
          '${last.substring(0, last.length - 1)}${last.endsWith('A') ? 'B' : 'A'}';
      refuses(tampered, 'SHA-256 mismatch');
      final other = encodeLibraryPackQr(
        encodeLibraryPack(
          packId: 'other-pack',
          name: 'Other Pack',
          version: '1.0.0',
          entries: [
            _entry(
              'filter-other-look',
              assets.AssetKind.filter,
              'Other Look',
              'filters/other-look.json',
              _json({
                'id': 'other-look',
                'kind': 'filter',
                'name': 'Other Look',
                'category': 'travel',
                'params': {'saturation': 1.2},
              }),
            ),
          ],
        ),
      );
      refuses([lines.first, ...other.skip(1)], 'mix different packs');
      refuses(['https://example.invalid/pack.json'], 'not a TongCut pack code');
      expect(
        () => encodeLibraryPackQr(Uint8List(kLibraryPackQrMaxBytes + 1)),
        throwsA(
          isA<LibraryPackException>().having(
            (e) => e.message,
            'message',
            contains('share the .tongcut-pack.json file instead'),
          ),
        ),
      );
    });

    testWidgets('settings share-code import installs the pack', (tester) async {
      // Real IO must start in the real-async zone (testWidgets
      // body is fake-async; a bare createTemp would hang).
      final root = await tester.runAsync(
        () => Directory.systemTemp.createTemp('tc-j-ui-'),
      );
      addTearDown(() => root!.delete(recursive: true));
      final store = LibraryPackStore(Directory('${root!.path}/library-packs'));
      final locale = AppLocaleController();
      final settings = AppSettingsController();
      addTearDown(locale.dispose);
      addTearDown(settings.dispose);
      Future<void> settleIo() async {
        for (var i = 0; i < 30; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
        }
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: SettingsScreen(
            localeController: locale,
            settingsController: settings,
            libraryPackStore: store,
          ),
        ),
      );
      await settleIo();
      await tester.scrollUntilVisible(
        find.byKey(const Key('settings-pack-code')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      expect(
        find.textContaining('never fetches packs from a URL'),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const Key('settings-pack-code')),
        encodeLibraryPackQr(parameterisedPack()).join('\n'),
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.ensureVisible(
        find.byKey(const Key('settings-pack-code-import')),
      );
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('settings-pack-code-import')));
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await settleIo();
      final installed = await tester.runAsync(store.listInstalled);
      expect(installed, hasLength(1));
      expect(installed!.single.packId, 'loop-pack');
    });
  });
}
