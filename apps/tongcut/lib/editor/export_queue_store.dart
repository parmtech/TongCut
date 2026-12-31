/// Persisted export queue (slice B, blueprint 1.11/6.11).
///
/// The queue manifest is one JSON file beside the drafts
/// (`<app-support>/export-queue.json`), written atomically
/// (temp + rename) on every queue mutation. Each entry carries
/// everything needed to re-encode after an app restart or after
/// leaving the editor: the job (preset, output path, state,
/// attempts, progress), the project snapshot taken at enqueue,
/// and the probed media bin snapshot. Nothing is re-derived
/// from the currently-open project, so a restored job encodes
/// exactly what was queued.
///
/// Restore semantics, honestly:
/// - queued jobs restore as queued and auto-resume;
/// - held/paused jobs restore held (user resumes explicitly);
/// - a job that was RUNNING when the app died restores as
///   paused/held with its partial deleted — no encoder
///   survived, so resume re-encodes from the start and the
///   panel says so (`interrupted` flag);
/// - failed jobs with attempts left restore as failed/retryable;
/// - completed/cancelled jobs are not persisted at all.
///
/// A corrupt manifest is quarantined to `<file>.corrupt-<ts>`
/// and reported, never silently dropped or half-restored.
library;

import 'dart:convert';
import 'dart:io';

import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// One persisted queue entry: job + snapshots.
class PersistedExport {
  PersistedExport({
    required this.job,
    required this.project,
    required this.bin,
    required this.coverAt,
    required this.interrupted,
  });

  final ExportJob job;
  final core.Project project;
  final Map<String, media.ProbedMediaAsset> bin;
  final Duration? coverAt;

  /// True when the job was running (or checkpoint-paused) and
  /// resume re-encodes from the start instead of continuing.
  final bool interrupted;

  Map<String, Object?> toJson() => {
    'job': {
      'id': job.id,
      'preset': job.preset.toJson(),
      'inputPath': job.inputPath,
      'finalOutputPath': job.finalOutputPath,
      'priority': job.priority,
      'maxAttempts': job.maxAttempts,
      'state': job.state.name,
      'attempts': job.attempts,
      'progress': job.progress,
      'failureReason': job.failureReason,
      'history': job.history,
    },
    'project': project.toJson(),
    'bin': [for (final asset in bin.values) asset.toJson()],
    'coverAtUs': coverAt?.inMicroseconds,
    'interrupted': interrupted,
  };

  factory PersistedExport.fromJson(Map<String, Object?> json) {
    Map<String, Object?> asMap(Object? raw, String what) {
      if (raw is Map) return raw.cast<String, Object?>();
      throw FormatException('export queue: $what is not an object');
    }

    final jobJson = asMap(json['job'], 'job');
    final rawState = jobJson['state'] as String? ?? 'queued';
    // Running at death -> held/interrupted. Completed/cancelled
    // should never be in the manifest; if they are, refuse the
    // entry rather than resurrecting a finished export.
    var interrupted = json['interrupted'] == true;
    final ExportJobState state;
    switch (rawState) {
      case 'queued':
        state = ExportJobState.queued;
      case 'paused':
        state = ExportJobState.paused;
      case 'running':
        state = ExportJobState.paused;
        interrupted = true;
      case 'failed':
        state = ExportJobState.failed;
      default:
        throw FormatException(
          'export queue: job state "$rawState" is not restorable',
        );
    }
    final job = ExportJob.restored(
      id: jobJson['id'] as String? ?? '',
      preset: ExportPreset.fromJson(asMap(jobJson['preset'], 'job.preset')),
      inputPath: jobJson['inputPath'] as String? ?? '',
      finalOutputPath: jobJson['finalOutputPath'] as String? ?? '',
      state: state,
      attempts: (jobJson['attempts'] as num?)?.toInt() ?? 0,
      progress: interrupted
          ? 0
          : ((jobJson['progress'] as num?)?.toDouble() ?? 0),
      failureReason: jobJson['failureReason'] as String?,
      priority: (jobJson['priority'] as num?)?.toInt() ?? 0,
      maxAttempts: (jobJson['maxAttempts'] as num?)?.toInt() ?? 3,
      history: [
        for (final h in (jobJson['history'] as List? ?? const [])) h.toString(),
      ],
    );
    final bin = <String, media.ProbedMediaAsset>{};
    for (final raw in (json['bin'] as List? ?? const [])) {
      final asset = media.ProbedMediaAsset.fromJson(asMap(raw, 'bin[]'));
      bin[asset.id] = asset;
    }
    final coverAtUs = (json['coverAtUs'] as num?)?.toInt();
    return PersistedExport(
      job: job,
      project: core.Project.fromJson(asMap(json['project'], 'project')),
      bin: bin,
      coverAt: coverAtUs == null ? null : Duration(microseconds: coverAtUs),
      interrupted: interrupted,
    );
  }
}

/// Result of loading the manifest: restored entries plus an
/// honest error string when the file was corrupt/quarantined.
class ExportQueueLoadResult {
  const ExportQueueLoadResult({required this.entries, this.error});
  final List<PersistedExport> entries;
  final String? error;
}

/// Atomic JSON manifest store. Synchronous IO like draft_store:
/// deterministic in widget tests and bounded (queue snapshots).
class ExportQueueStore {
  ExportQueueStore(this.file);

  final File file;

  static const int manifestVersion = 1;

  /// Writes [entries] atomically. Terminal jobs must already be
  /// filtered by the caller; an empty list deletes the manifest
  /// so a cleared queue does not resurrect.
  void save(List<PersistedExport> entries) {
    if (entries.isEmpty) {
      if (file.existsSync()) file.deleteSync();
      return;
    }
    file.parent.createSync(recursive: true);
    final temp = File(
      '${file.path}.tmp-${DateTime.now().microsecondsSinceEpoch}',
    );
    temp.writeAsStringSync(
      jsonEncode({
        'version': manifestVersion,
        'entries': [for (final e in entries) e.toJson()],
      }),
      flush: true,
    );
    temp.renameSync(file.path);
  }

  /// Loads the manifest. Missing file = empty queue. Corrupt
  /// file = quarantined + error, empty queue (never a crash,
  /// never a silent half-restore). Entries that individually
  /// fail to parse are skipped with the error naming them;
  /// valid siblings still restore.
  ExportQueueLoadResult load() {
    if (!file.existsSync()) {
      return const ExportQueueLoadResult(entries: []);
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(file.readAsStringSync());
    } on Object catch (e) {
      return ExportQueueLoadResult(
        entries: const [],
        error: _quarantine('unreadable export queue manifest: $e'),
      );
    }
    if (decoded is! Map || decoded['version'] != manifestVersion) {
      return ExportQueueLoadResult(
        entries: const [],
        error: _quarantine('export queue manifest has an unknown version'),
      );
    }
    final entries = <PersistedExport>[];
    final problems = <String>[];
    final rawEntries = decoded['entries'];
    if (rawEntries is! List) {
      return ExportQueueLoadResult(
        entries: const [],
        error: _quarantine('export queue manifest entries are malformed'),
      );
    }
    for (var i = 0; i < rawEntries.length; i++) {
      try {
        final raw = rawEntries[i];
        if (raw is! Map) throw const FormatException('entry not an object');
        entries.add(PersistedExport.fromJson(raw.cast<String, Object?>()));
      } on Object catch (e) {
        problems.add('entry ${i + 1}: $e');
      }
    }
    return ExportQueueLoadResult(
      entries: entries,
      error: problems.isEmpty
          ? null
          : 'Some queued exports could not be restored '
                '(${problems.join('; ')}). The rest were restored.',
    );
  }

  String _quarantine(String reason) {
    try {
      final stamp = DateTime.now().microsecondsSinceEpoch;
      file.renameSync('${file.path}.corrupt-$stamp');
      return '$reason. The corrupt queue file was kept as '
          '${file.path}.corrupt-$stamp; no exports were restored '
          'from it.';
    } on Object {
      return '$reason. No exports were restored from it.';
    }
  }
}
