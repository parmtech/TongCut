import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:tongcut_beauty/tongcut_beauty.dart' as beauty;
import 'package:tongcut_core/tongcut_core.dart' as core;

import 'user_template.dart';

/// Real on-disk draft persistence for the home screen (L2).
///
/// Layout inside [root]:
/// - `<project-id>.tongcut` — explicit save, core schema-v1 envelope
///   ([core.TongcutFormat]), written atomically (temp file + rename)
///   so a crash mid-write never leaves a torn draft.
/// - `<project-id>.autosave.json` — [core.AutosaveSnapshot] written by
///   the debounced autosaver while the editor is open. A snapshot
///   newer than the explicit save (or with no explicit save) is a
///   crash-recovery candidate on next launch.
/// - `templates/<id>.tongcut-template.json` — the user's own saved
///   templates (sanitised snapshots, see user_template.dart).
/// - `<name>.photo.json` — saved photo-mode sessions
///   ([beauty.PhotoEditSession.toJson]).
///
/// All operations are synchronous: draft JSON is small, and sync IO
/// keeps home-screen state deterministic (and widget-testable).
/// Corrupt files are reported, never silently dropped or half-loaded.
///
/// Root resolution: `$TONGCUT_DRAFTS_DIR` if set (explicit override,
/// any platform). On Android/iOS the root is the app-support
/// drafts directory reported by the platform channel (M2,
/// `resolveDraftsDirectory` in drafts_directory.dart) — there is
/// **no temp fallback on mobile**: [DraftStore.defaultRoot] throws
/// there instead of silently putting drafts somewhere the OS may
/// purge. On desktop [DraftStore.defaultRoot] is
/// `$HOME/.tongcut/drafts`, else `<systemTemp>/tongcut/drafts`
/// (desktop temp is only reached when no home directory exists).
class DraftStore {
  DraftStore(
    this.root, {
    core.TongcutFormat? format,
    DateTime Function()? clock,
  }) : format = format ?? core.TongcutFormat(),
       _clock = clock ?? DateTime.now;

  /// Directory holding draft/autosave/photo files.
  final Directory root;

  /// `.tongcut` reader/writer (core schema v1 + migrations).
  final core.TongcutFormat format;

  final DateTime Function() _clock;

  core.AutosavePolicy get _autosavePolicy =>
      core.AutosavePolicy(format: format);

  /// Synchronous default drafts directory (desktop + explicit
  /// override only; see class doc). On Android/iOS without an
  /// override this throws [StateError]: the mobile root is async
  /// (platform channel) and must come from
  /// `resolveDraftsDirectory` — never from a temp fallback.
  static Directory defaultRoot() => rootFor(
    environment: Platform.environment,
    isMobile: Platform.isAndroid || Platform.isIOS,
    systemTempPath: Directory.systemTemp.path,
  );

  /// Pure root rules behind [defaultRoot], injectable for tests.
  ///
  /// [isMobile] true + no `$TONGCUT_DRAFTS_DIR` override throws:
  /// mobile drafts belong in app-support, resolved asynchronously
  /// through the platform channel. The temp path is a desktop-only
  /// last resort when there is no home directory.
  static Directory rootFor({
    required Map<String, String> environment,
    required bool isMobile,
    required String systemTempPath,
  }) {
    final override = environment['TONGCUT_DRAFTS_DIR'];
    if (override != null && override.trim().isNotEmpty) {
      return Directory(override.trim());
    }
    if (isMobile) {
      throw StateError(
        'Mobile drafts directory must be resolved through the '
        'platform channel (app-support); there is no temp fallback '
        'on Android/iOS. Use resolveDraftsDirectory().',
      );
    }
    final home = environment['HOME'];
    if (home != null && home.trim().isNotEmpty) {
      return Directory('$home/.tongcut/drafts');
    }
    return Directory('$systemTempPath/tongcut/drafts');
  }

  static String _safeId(String id) {
    final safe = id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (safe.isEmpty || safe == '.' || safe == '..') {
      throw ArgumentError.value(id, 'id', 'Not a usable draft id');
    }
    return safe;
  }

  File draftFile(String projectId) =>
      File('${root.path}/${_safeId(projectId)}.tongcut');

  File autosaveFile(String projectId) =>
      File('${root.path}/${_safeId(projectId)}.autosave.json');

  void _ensureRoot() {
    if (!root.existsSync()) root.createSync(recursive: true);
  }

  void _writeAtomic(File target, String contents) {
    _ensureRoot();
    final tmp = File('${target.path}.tmp-${_clock().microsecondsSinceEpoch}');
    tmp.writeAsStringSync(contents, flush: true);
    tmp.renameSync(target.path);
  }

  /// Explicitly saves [project] as `<id>.tongcut` (atomic).
  /// Returns the written file. Clears any autosave that is not newer
  /// than this save, since the explicit save now covers it.
  File saveProject(core.Project project) {
    final file = draftFile(project.id);
    _writeAtomic(file, format.encodeToString(project));
    final autosave = readAutosave(project.id);
    if (autosave != null &&
        !autosave.savedAt.isAfter(project.modifiedAt.toUtc())) {
      discardAutosave(project.id);
    }
    return file;
  }

  /// Loads one draft by id. Throws [FormatException] if corrupt,
  /// [FileSystemException] if missing.
  core.Project loadProject(String projectId) =>
      format.decodeString(draftFile(projectId).readAsStringSync());

  bool draftExists(String projectId) => draftFile(projectId).existsSync();

  /// Deletes a draft and its autosave. Missing files are fine.
  void deleteProject(String projectId) {
    final file = draftFile(projectId);
    if (file.existsSync()) file.deleteSync();
    discardAutosave(projectId);
  }

  /// Renames a draft in place (same id/file, new name + modifiedAt).
  core.Project renameProject(String projectId, String newName) {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(newName, 'newName', 'Must not be empty');
    }
    final renamed = loadProject(projectId)
        .copyWith(name: trimmed)
        .touched(_clock());
    saveProject(renamed);
    return renamed;
  }

  /// Duplicates a draft under [newId] (name gains " copy").
  core.Project duplicateProject(String projectId, {required String newId}) {
    final source = loadProject(projectId);
    final now = _clock().toUtc();
    final copy = source.copyWith(
      id: newId,
      name: '${source.name} copy',
      createdAt: now,
      modifiedAt: now,
    );
    saveProject(copy);
    return copy;
  }

  /// Writes an autosave snapshot for [project] at editor [revision].
  core.AutosaveSnapshot writeAutosave(
    core.Project project, {
    required int revision,
    DateTime? now,
  }) {
    final snapshot = _autosavePolicy.createSnapshot(
      project,
      revision: revision,
      now: now ?? _clock(),
    );
    _writeAtomic(autosaveFile(project.id), snapshot.toJsonString());
    return snapshot;
  }

  /// Reads the autosave snapshot for [projectId], or null if absent
  /// or corrupt (corrupt snapshots are never offered for recovery;
  /// see [list] for the corrupt report).
  core.AutosaveSnapshot? readAutosave(String projectId) {
    final file = autosaveFile(projectId);
    if (!file.existsSync()) return null;
    try {
      return core.AutosaveSnapshot.fromJsonString(file.readAsStringSync());
    } on FormatException {
      return null;
    }
  }

  void discardAutosave(String projectId) {
    final file = autosaveFile(projectId);
    if (file.existsSync()) file.deleteSync();
  }

  /// Restores the autosave for [projectId] as the explicit draft
  /// (crash recovery), clearing the snapshot. Returns the project.
  core.Project restoreAutosave(String projectId) {
    final snapshot = readAutosave(projectId);
    if (snapshot == null) {
      throw StateError('No intact autosave for draft "$projectId"');
    }
    final project = _autosavePolicy.restore(snapshot);
    saveProject(project);
    discardAutosave(projectId);
    return project;
  }

  /// Lists drafts (newest modified first), corrupt files, and
  /// crash-recovery candidates (intact autosaves newer than their
  /// explicit save, or with no explicit save at all).
  DraftListing list() {
    _ensureRoot();
    final drafts = <DraftSummary>[];
    final corrupt = <CorruptDraftFile>[];
    final explicitModified = <String, DateTime>{};
    final autosaves = <String, core.AutosaveSnapshot>{};

    for (final entity in root.listSync()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (name.endsWith('.tongcut')) {
        try {
          final project = format.decodeString(entity.readAsStringSync());
          explicitModified[project.id] = project.modifiedAt.toUtc();
          drafts.add(
            DraftSummary(
              project: project,
              file: entity,
              fileBytes: entity.lengthSync(),
            ),
          );
        } on FormatException catch (e) {
          corrupt.add(CorruptDraftFile(file: entity, error: e.message));
        } on FileSystemException catch (e) {
          corrupt.add(CorruptDraftFile(file: entity, error: e.message));
        }
      } else if (name.endsWith('.autosave.json')) {
        try {
          final snapshot = core.AutosaveSnapshot.fromJsonString(
            entity.readAsStringSync(),
          );
          autosaves[snapshot.projectId] = snapshot;
        } on FormatException catch (e) {
          corrupt.add(CorruptDraftFile(file: entity, error: e.message));
        } on FileSystemException catch (e) {
          corrupt.add(CorruptDraftFile(file: entity, error: e.message));
        }
      }
    }

    drafts.sort((a, b) => b.project.modifiedAt.compareTo(a.project.modifiedAt));
    final recovery = <RecoveryCandidate>[
      for (final snapshot in autosaves.values)
        if (_autosavePolicy.isRecoveryCandidate(
          snapshot,
          lastExplicitSaveAt: explicitModified[snapshot.projectId],
        ))
          RecoveryCandidate(
            snapshot: snapshot,
            project: _autosavePolicy.restore(snapshot),
            hasExplicitDraft: explicitModified.containsKey(snapshot.projectId),
          ),
    ]..sort((a, b) => b.snapshot.savedAt.compareTo(a.snapshot.savedAt));

    return DraftListing(
      drafts: List.unmodifiable(drafts),
      corrupt: List.unmodifiable(corrupt),
      recovery: List.unmodifiable(recovery),
    );
  }

  // --- user templates ---------------------------------------------------

  Directory get templatesDir => Directory('${root.path}/templates');

  File userTemplateFile(String templateId) => File(
    '${templatesDir.path}/${_safeId(templateId)}${UserTemplate.fileExtension}',
  );

  /// Saves [template] as `templates/<id>.tongcut-template.json`
  /// (atomic). Returns the written file.
  File saveUserTemplate(UserTemplate template) {
    if (!templatesDir.existsSync()) templatesDir.createSync(recursive: true);
    final file = userTemplateFile(template.id);
    final tmp = File('${file.path}.tmp-${_clock().microsecondsSinceEpoch}');
    tmp.writeAsStringSync(template.encodeToString(), flush: true);
    tmp.renameSync(file.path);
    return file;
  }

  /// All saved user templates, newest first. Corrupt template files
  /// are reported in [UserTemplateListing.corrupt], never hidden.
  UserTemplateListing listUserTemplates() {
    if (!templatesDir.existsSync()) {
      return const UserTemplateListing(templates: [], corrupt: []);
    }
    final templates = <UserTemplate>[];
    final corrupt = <CorruptDraftFile>[];
    for (final entity in templatesDir.listSync()) {
      if (entity is! File ||
          !entity.path.endsWith(UserTemplate.fileExtension)) {
        continue;
      }
      try {
        templates.add(UserTemplate.fromJsonString(entity.readAsStringSync()));
      } on FormatException catch (e) {
        corrupt.add(CorruptDraftFile(file: entity, error: e.message));
      } on FileSystemException catch (e) {
        corrupt.add(CorruptDraftFile(file: entity, error: e.message));
      }
    }
    templates.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return UserTemplateListing(
      templates: List.unmodifiable(templates),
      corrupt: List.unmodifiable(corrupt),
    );
  }

  UserTemplate loadUserTemplate(String templateId) =>
      UserTemplate.fromJsonString(
        userTemplateFile(templateId).readAsStringSync(),
      );

  void deleteUserTemplate(String templateId) {
    final file = userTemplateFile(templateId);
    if (file.existsSync()) file.deleteSync();
  }

  /// Exports [template] as a shareable template file at [targetPath]
  /// (parent directories created). The file is the sanitised
  /// snapshot only — no user media, no local paths.
  File exportUserTemplateFile(UserTemplate template, String targetPath) {
    final target = File(targetPath.trim());
    if (target.path.isEmpty) {
      throw ArgumentError.value(targetPath, 'targetPath', 'Must not be empty');
    }
    target.parent.createSync(recursive: true);
    target.writeAsStringSync(template.encodeToString(), flush: true);
    return target;
  }

  /// Imports a shared template file at [sourcePath] into the user's
  /// templates under [newId] (so importing never overwrites an
  /// existing template). Throws [FormatException] for files that
  /// are not supported TongCut templates.
  UserTemplate importUserTemplateFile(
    String sourcePath, {
    required String newId,
  }) {
    final parsed = UserTemplate.fromJsonString(
      File(sourcePath.trim()).readAsStringSync(),
    );
    final imported = UserTemplate(
      id: newId,
      name: parsed.name,
      createdAt: _clock().toUtc(),
      snapshot: parsed.snapshot,
    );
    saveUserTemplate(imported);
    return imported;
  }

  // --- photo sessions -------------------------------------------------

  File photoFile(String name) =>
      File('${root.path}/${_safeId(name)}.photo.json');

  /// Saves a photo-mode session as `<name>.photo.json` (atomic).
  File savePhotoSession(String name, beauty.PhotoEditSession session) {
    final file = photoFile(name);
    _writeAtomic(
      file,
      const JsonEncoder.withIndent('  ').convert({
        'kind': 'tongcut-photo-session',
        'name': name,
        'savedAt': _clock().toUtc().toIso8601String(),
        'session': session.toJson(),
      }),
    );
    return file;
  }

  beauty.PhotoEditSession loadPhotoSession(String name) {
    final decoded = jsonDecode(photoFile(name).readAsStringSync());
    if (decoded is! Map || decoded['kind'] != 'tongcut-photo-session') {
      throw const FormatException('Not a TongCut photo session file');
    }
    final raw = decoded['session'];
    if (raw is! Map) {
      throw const FormatException('Photo session file has no session');
    }
    return beauty.PhotoEditSession.fromJson(raw.cast<String, Object?>());
  }

  /// Names of saved photo sessions, newest file first.
  List<String> listPhotoSessions() {
    _ensureRoot();
    final files = [
      for (final entity in root.listSync())
        if (entity is File && entity.path.endsWith('.photo.json')) entity,
    ]..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    return [
      for (final file in files)
        file.uri.pathSegments.last.replaceAll('.photo.json', ''),
    ];
  }
}

/// One saved draft as shown on the home screen.
class DraftSummary {
  const DraftSummary({
    required this.project,
    required this.file,
    required this.fileBytes,
  });

  final core.Project project;
  final File file;
  final int fileBytes;

  int get clipCount =>
      project.timeline.tracks.fold(0, (sum, track) => sum + track.clips.length);
}

/// A draft/autosave file that could not be parsed. Surfaced on the
/// home screen with its error; never silently hidden.
class CorruptDraftFile {
  const CorruptDraftFile({required this.file, required this.error});

  final File file;
  final String error;

  String get fileName => file.uri.pathSegments.last;
}

/// An intact autosave newer than the explicit save: offer recovery.
class RecoveryCandidate {
  const RecoveryCandidate({
    required this.snapshot,
    required this.project,
    required this.hasExplicitDraft,
  });

  final core.AutosaveSnapshot snapshot;

  /// The project the snapshot would restore.
  final core.Project project;

  /// False when the crash happened before any explicit save.
  final bool hasExplicitDraft;
}

/// Result of [DraftStore.list].
class DraftListing {
  const DraftListing({
    required this.drafts,
    required this.corrupt,
    required this.recovery,
  });

  final List<DraftSummary> drafts;
  final List<CorruptDraftFile> corrupt;
  final List<RecoveryCandidate> recovery;

  bool get isEmpty => drafts.isEmpty && corrupt.isEmpty && recovery.isEmpty;
}

/// Result of [DraftStore.listUserTemplates].
class UserTemplateListing {
  const UserTemplateListing({required this.templates, required this.corrupt});
  final List<UserTemplate> templates;
  final List<CorruptDraftFile> corrupt;
}

/// Debounced autosaver: feed it every editor change; it writes one
/// snapshot after [core.AutosavePolicy.interval] of quiet, per core
/// policy. [flush] forces a pending write (e.g. before closing).
class DraftAutosaver {
  DraftAutosaver(this.store, {core.AutosavePolicy? policy})
    : policy = policy ?? core.AutosavePolicy();

  final DraftStore store;
  final core.AutosavePolicy policy;

  Timer? _timer;
  core.Project? _pending;
  int _pendingRevision = 0;
  int? _lastSavedRevision;
  DateTime? _lastChangeAt;

  int get lastSavedRevision => _lastSavedRevision ?? -1;
  bool get hasPending => _pending != null;

  /// Records a change to [project] at editor [revision].
  void onChanged(core.Project project, int revision) {
    _pending = project;
    _pendingRevision = revision;
    _lastChangeAt = DateTime.now();
    _timer?.cancel();
    _timer = Timer(policy.interval, flush);
  }

  /// Writes the pending snapshot now if policy says it is due
  /// (or unconditionally when [force] is true).
  bool flush({bool force = false}) {
    final project = _pending;
    if (project == null) return false;
    final due =
        force ||
        policy.shouldAutosave(
          currentRevision: _pendingRevision,
          lastSavedRevision: _lastSavedRevision,
          now: DateTime.now(),
          lastChangeAt: _lastChangeAt,
        );
    if (!due) {
      // Burst still settling; re-check after the remaining quiet time.
      _timer?.cancel();
      _timer = Timer(policy.interval, flush);
      return false;
    }
    store.writeAutosave(project, revision: _pendingRevision);
    _lastSavedRevision = _pendingRevision;
    _pending = null;
    return true;
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}
