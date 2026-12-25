import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut_beauty/tongcut_beauty.dart' as beauty;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut/home/draft_store.dart';
import 'package:tongcut/home/template_catalog.dart';

void main() {
  late Directory tempDir;
  late DraftStore store;
  final t0 = DateTime.utc(2026, 12, 26, 9);

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tongcut-l2-drafts');
    store = DraftStore(tempDir, clock: () => t0);
  });

  tearDown(() async {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  core.Project project(String id, String name, DateTime modified) =>
      newEmptyProject(id: id, now: t0, name: name).touched(modified);

  group('draft persistence (.tongcut)', () {
    test('save then load round-trips through core format', () {
      final p = project('project-1', 'First', t0);
      final file = store.saveProject(p);
      expect(file.path, endsWith('project-1.tongcut'));
      expect(file.readAsStringSync(), contains('"format": "tongcut"'));
      expect(store.loadProject('project-1'), p);
      expect(store.draftExists('project-1'), isTrue);
      // Atomic write leaves no temp files behind.
      expect(
        tempDir.listSync().where((e) => e.path.contains('.tmp-')),
        isEmpty,
      );
    });

    test('list sorts newest first and reports clip counts', () {
      store.saveProject(project('project-a', 'Old', t0));
      store.saveProject(
        project('project-b', 'New', t0.add(const Duration(hours: 1))),
      );
      final listing = store.list();
      expect(listing.drafts.map((d) => d.project.id), [
        'project-b',
        'project-a',
      ]);
      expect(listing.corrupt, isEmpty);
      expect(listing.recovery, isEmpty);
    });

    test('corrupt draft is reported, not hidden or half-loaded', () {
      store.saveProject(project('project-ok', 'OK', t0));
      File('${tempDir.path}/project-bad.tongcut')
          .writeAsStringSync('{"format":"tongcut","schemaVersion":99}');
      File('${tempDir.path}/project-junk.tongcut')
          .writeAsStringSync('not json at all');
      final listing = store.list();
      expect(listing.drafts.single.project.id, 'project-ok');
      expect(
        listing.corrupt.map((c) => c.fileName),
        containsAll(['project-bad.tongcut', 'project-junk.tongcut']),
      );
      expect(
        () => store.loadProject('project-bad'),
        throwsA(isA<FormatException>()),
      );
    });

    test('rename, duplicate, delete', () {
      store.saveProject(project('project-1', 'First', t0));
      final renamed = store.renameProject('project-1', 'Renamed');
      expect(renamed.name, 'Renamed');
      expect(store.loadProject('project-1').name, 'Renamed');
      expect(() => store.renameProject('project-1', '  '), throwsArgumentError);

      final copy = store.duplicateProject('project-1', newId: 'project-2');
      expect(copy.name, 'Renamed copy');
      expect(store.list().drafts, hasLength(2));

      store.deleteProject('project-1');
      expect(store.draftExists('project-1'), isFalse);
      expect(store.list().drafts.single.project.id, 'project-2');
    });

    test('unsafe ids cannot escape the drafts directory', () {
      final p = project('../evil', 'Evil', t0);
      final file = store.saveProject(p);
      expect(file.parent.path, tempDir.path);
      expect(File('${tempDir.parent.path}/evil.tongcut').existsSync(), isFalse);
    });
  });

  group('autosave + crash recovery', () {
    test('autosave newer than explicit save is a recovery candidate', () {
      store.saveProject(project('project-1', 'Saved', t0));
      final edited = project(
        'project-1',
        'Edited after save',
        t0.add(const Duration(minutes: 5)),
      );
      store.writeAutosave(
        edited,
        revision: 3,
        now: t0.add(const Duration(minutes: 5)),
      );

      final listing = store.list();
      expect(listing.recovery, hasLength(1));
      expect(listing.recovery.single.project.name, 'Edited after save');
      expect(listing.recovery.single.hasExplicitDraft, isTrue);

      final restored = store.restoreAutosave('project-1');
      expect(restored.name, 'Edited after save');
      expect(store.loadProject('project-1').name, 'Edited after save');
      expect(store.list().recovery, isEmpty);
      expect(store.readAutosave('project-1'), isNull);
    });

    test('orphan autosave (crash before first save) is recoverable', () {
      store.writeAutosave(
        project('project-x', 'Unsaved work', t0),
        revision: 1,
        now: t0,
      );
      final listing = store.list();
      expect(listing.drafts, isEmpty);
      expect(listing.recovery.single.hasExplicitDraft, isFalse);
      expect(store.restoreAutosave('project-x').name, 'Unsaved work');
      expect(store.draftExists('project-x'), isTrue);
    });

    test('explicit save clears a covered autosave; discard works', () {
      final p = project('project-1', 'V1', t0);
      store.writeAutosave(p, revision: 1, now: t0);
      store.saveProject(p.touched(t0.add(const Duration(minutes: 1))));
      expect(store.readAutosave('project-1'), isNull);
      expect(store.list().recovery, isEmpty);

      store.writeAutosave(
        p,
        revision: 2,
        now: t0.add(const Duration(minutes: 2)),
      );
      store.discardAutosave('project-1');
      expect(store.readAutosave('project-1'), isNull);
    });

    test('corrupt autosave is reported and never offered', () {
      store.saveProject(project('project-1', 'Saved', t0));
      File('${tempDir.path}/project-1.autosave.json')
          .writeAsStringSync('{"kind":"tongcut-autosave","checksum":"x"}');
      final listing = store.list();
      expect(listing.recovery, isEmpty);
      expect(listing.corrupt.single.fileName, 'project-1.autosave.json');
      expect(() => store.restoreAutosave('project-1'), throwsStateError);
    });

    test('debounced autosaver writes once after quiet, flush forces', () async {
      final autosaver = DraftAutosaver(
        store,
        policy: core.AutosavePolicy(interval: const Duration(milliseconds: 30)),
      );
      autosaver.onChanged(project('project-1', 'A', t0), 1);
      autosaver.onChanged(project('project-1', 'B', t0), 2);
      expect(store.readAutosave('project-1'), isNull);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(store.readAutosave('project-1')?.revision, 2);
      expect(autosaver.lastSavedRevision, 2);

      autosaver.onChanged(project('project-1', 'C', t0), 3);
      expect(autosaver.flush(force: true), isTrue);
      expect(store.readAutosave('project-1')?.revision, 3);
      autosaver.dispose();
    });
  });

  group('photo sessions', () {
    test('save/list/load round-trips the photo-mode model', () {
      final session = beauty.PhotoEditSession(
        imageRef: '/tmp/pic.jpg',
        imageWidth: 4000,
        imageHeight: 3000,
      ).withAspect(beauty.PhotoAspect.square);
      final withEdits = beauty.PhotoEditSession(
        imageRef: session.imageRef,
        imageWidth: session.imageWidth,
        imageHeight: session.imageHeight,
        aspect: session.aspect,
        crop: session.crop,
        rotationQuarterTurns: 1,
        flipHorizontal: true,
        filter: beauty.PhotoFilterChoice(filterId: 'matte-lemon', strength: 70),
        beauty: beauty.BeautySettings.identity.withStrength(
          beauty.BeautyParameter.skinSmooth,
          40,
        ),
        texts: const [
          beauty.PhotoTextOverlay(
            id: 'text-1',
            text: 'Hello',
            bounds: beauty.NormRect(0.1, 0.8, 0.8, 0.12),
          ),
        ],
        stickers: const [
          beauty.PhotoSticker(
            id: 'sticker-1',
            assetId: 'lemon',
            bounds: beauty.NormRect(0.75, 0.05, 0.2, 0.2),
          ),
        ],
      );
      store.savePhotoSession('photo-pic', withEdits);
      expect(store.listPhotoSessions(), ['photo-pic']);
      final loaded = store.loadPhotoSession('photo-pic');
      expect(loaded.imageRef, '/tmp/pic.jpg');
      expect(loaded.aspect, beauty.PhotoAspect.square);
      expect(loaded.rotationQuarterTurns, 1);
      expect(loaded.flipHorizontal, isTrue);
      expect(loaded.filter?.filterId, 'matte-lemon');
      expect(loaded.filter?.strength, 70);
      expect(loaded.beauty.strengthOf(beauty.BeautyParameter.skinSmooth), 40);
      expect(loaded.texts.single.text, 'Hello');
      expect(loaded.stickers.single.assetId, 'lemon');
      expect(loaded.outputPixelSize, withEdits.outputPixelSize);
    });
  });
}
