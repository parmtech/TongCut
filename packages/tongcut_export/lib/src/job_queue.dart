/// Export job queue model (S8): progress / cancel / pause / resume,
/// failure + retry, and the gallery rule.
///
/// Gallery rule: a partial export must NEVER appear in the gallery. Jobs
/// write to a temp path (`<final>.part`); only [ExportQueue.complete]
/// promotes temp -> final and flips [ExportJob.galleryVisible]. Cancel
/// and failure mark the partial for deletion. The platform layer performs
/// the actual file operations named by [ExportJob.pendingFileAction];
/// this model decides *when* they are allowed.
library;

import 'presets.dart';

enum ExportJobState {
  queued,
  running,
  paused,
  completed,
  failed,
  cancelled,
}

/// File operation the platform layer must perform for a job, as decided
/// by the last state transition. [none] means nothing is owed.
enum PendingFileAction {
  none,

  /// Delete the temp/partial file (cancel or failure). The final path
  /// must not be created and nothing goes to the gallery.
  deletePartial,

  /// Atomically move temp -> final, then publish to the gallery.
  promoteToFinalAndPublish,
}

class ExportJob {
  ExportJob({
    required this.id,
    required this.preset,
    required this.inputPath,
    required this.finalOutputPath,
    this.priority = 0,
    this.maxAttempts = 3,
  }) : tempOutputPath = '$finalOutputPath.part' {
    if (id.trim().isEmpty) {
      throw ArgumentError.value(id, 'id', 'job id must not be empty');
    }
    if (maxAttempts < 1) {
      throw ArgumentError.value(maxAttempts, 'maxAttempts', 'must be >= 1');
    }
    if (!finalOutputPath.endsWith('.${preset.container.extension}')) {
      throw ArgumentError('finalOutputPath "$finalOutputPath" must end '
          'with .${preset.container.extension} for ${preset.id}');
    }
  }

  final String id;
  final ExportPreset preset;
  final String inputPath;

  /// Where the finished file belongs. Nothing may be written here until
  /// completion promotes the temp file.
  final String finalOutputPath;

  /// Where the encoder writes while running.
  final String tempOutputPath;

  /// Higher runs first; FIFO within equal priority.
  final int priority;
  final int maxAttempts;

  ExportJobState _state = ExportJobState.queued;
  double _progress = 0;
  int _attempts = 0;
  String? _failureReason;
  PendingFileAction _pendingFileAction = PendingFileAction.none;
  final List<String> _history = ['queued'];

  ExportJobState get state => _state;

  /// 0..1. Monotonic within an attempt; reset only by retry.
  double get progress => _progress;

  /// Attempts started so far (incremented when a job starts running).
  int get attempts => _attempts;
  String? get failureReason => _failureReason;
  PendingFileAction get pendingFileAction => _pendingFileAction;

  /// Transition log for diagnostics/support ("queued", "running#1",
  /// "paused", "failed: ...", "completed", ...).
  List<String> get history => List.unmodifiable(_history);

  /// Rebuilds a job from persisted queue state (slice B).
  /// [state] must be queued/paused/failed: a job that was
  /// running when the app died is restored by the caller as
  /// paused (held, partial deleted, resume re-encodes), never
  /// as running — no encoder survived the restart.
  factory ExportJob.restored({
    required String id,
    required ExportPreset preset,
    required String inputPath,
    required String finalOutputPath,
    required ExportJobState state,
    required int attempts,
    required double progress,
    String? failureReason,
    int priority = 0,
    int maxAttempts = 3,
    List<String> history = const [],
  }) {
    if (state == ExportJobState.running ||
        state == ExportJobState.completed ||
        state == ExportJobState.cancelled) {
      throw ArgumentError.value(
        state,
        'state',
        'restored jobs are queued/paused/failed only',
      );
    }
    if (attempts < 0 || progress.isNaN || progress < 0 || progress > 1) {
      throw ArgumentError('restored attempts/progress out of range');
    }
    final job = ExportJob(
      id: id,
      preset: preset,
      inputPath: inputPath,
      finalOutputPath: finalOutputPath,
      priority: priority,
      maxAttempts: maxAttempts,
    );
    job._state = state;
    job._attempts = attempts;
    job._progress = state == ExportJobState.failed ? 0 : progress;
    job._failureReason = failureReason;
    job._history
      ..clear()
      ..addAll(history.isEmpty ? ['restored-${state.name}'] : history)
      ..add('restored-${state.name}');
    return job;
  }

  bool get isTerminal =>
      _state == ExportJobState.completed ||
      _state == ExportJobState.cancelled ||
      (_state == ExportJobState.failed && !canRetry);

  bool get canRetry =>
      _state == ExportJobState.failed && _attempts < maxAttempts;

  /// THE gallery rule: only a completed (promoted) job is gallery-visible.
  /// Running/paused/failed/cancelled partials never are.
  bool get galleryVisible => _state == ExportJobState.completed;
}

/// FIFO-with-priority queue. [maxConcurrent] defaults to 1: parallel
/// encodes on a phone mostly buy heat and memory pressure.
class ExportQueue {
  ExportQueue({this.maxConcurrent = 1}) {
    if (maxConcurrent < 1) {
      throw ArgumentError.value(maxConcurrent, 'maxConcurrent', 'must be >= 1');
    }
  }

  final int maxConcurrent;
  final List<ExportJob> _jobs = [];

  List<ExportJob> get jobs => List.unmodifiable(_jobs);
  int get runningCount =>
      _jobs.where((j) => j.state == ExportJobState.running).length;
  bool get hasActiveWork => _jobs.any((j) =>
      j.state == ExportJobState.queued ||
      j.state == ExportJobState.running ||
      j.state == ExportJobState.paused);

  /// Mean progress over non-cancelled jobs (completed count as 1).
  /// 0 for an empty queue.
  double get overallProgress {
    final counted =
        _jobs.where((j) => j.state != ExportJobState.cancelled).toList();
    if (counted.isEmpty) return 0;
    final sum = counted.fold<double>(0,
        (a, j) => a + (j.state == ExportJobState.completed ? 1 : j.progress));
    return sum / counted.length;
  }

  ExportJob jobById(String id) => _jobs.firstWhere((j) => j.id == id,
      orElse: () => throw ArgumentError.value(id, 'id', 'no such job'));

  /// Add a job. Duplicate ids and duplicate final output paths among
  /// non-terminal jobs are refused — two jobs racing one output file is
  /// how partials end up in galleries.
  void enqueue(ExportJob job) {
    if (_jobs.any((j) => j.id == job.id)) {
      throw ArgumentError.value(job.id, 'id', 'duplicate job id');
    }
    if (_jobs.any(
        (j) => !j.isTerminal && j.finalOutputPath == job.finalOutputPath)) {
      throw ArgumentError.value(job.finalOutputPath, 'finalOutputPath',
          'another active job already targets this output');
    }
    _jobs.add(job);
  }

  /// Start queued jobs while slots are free. Returns jobs started.
  /// Highest priority first, FIFO within a priority.
  List<ExportJob> startNext() {
    final started = <ExportJob>[];
    while (runningCount < maxConcurrent) {
      final queued =
          _jobs.where((j) => j.state == ExportJobState.queued).toList();
      if (queued.isEmpty) break;
      queued.sort((a, b) {
        final byPriority = b.priority.compareTo(a.priority);
        if (byPriority != 0) return byPriority;
        return _jobs.indexOf(a).compareTo(_jobs.indexOf(b));
      });
      final job = queued.first;
      job._state = ExportJobState.running;
      job._attempts++;
      job._failureReason = null;
      job._pendingFileAction = PendingFileAction.none;
      job._history.add('running#${job._attempts}');
      started.add(job);
    }
    return started;
  }

  void _require(ExportJob job, Set<ExportJobState> allowed, String verb) {
    if (!allowed.contains(job.state)) {
      throw StateError(
          'cannot $verb job ${job.id} while it is ${job.state.name}');
    }
  }

  /// Report encoder progress. Only while running; must be in 0..1 and
  /// must not go backwards within an attempt (a regressing encoder is a
  /// bug to surface, not paper over). Progress 1.0 alone does NOT
  /// complete the job — only [complete] promotes to the gallery.
  void updateProgress(String id, double progress) {
    final job = jobById(id);
    _require(job, {ExportJobState.running}, 'report progress for');
    if (progress.isNaN || progress < 0 || progress > 1) {
      throw ArgumentError.value(progress, 'progress', 'must be in 0..1');
    }
    if (progress < job._progress) {
      throw ArgumentError.value(progress, 'progress',
          'must not regress below ${job._progress} within an attempt');
    }
    job._progress = progress;
  }

  /// Pause a running job (its temp file stays; resume continues
  /// it) or hold a queued job before it starts (batch queue: the
  /// job simply does not start until resumed). Either way it is
  /// still not gallery-visible. A paused job that had started
  /// keeps its progress; a held queued job has none.
  void pause(String id) {
    final job = jobById(id);
    _require(job, {ExportJobState.running, ExportJobState.queued}, 'pause');
    final wasQueued = job._state == ExportJobState.queued;
    job._state = ExportJobState.paused;
    job._history.add(wasQueued ? 'paused-queued' : 'paused');
  }

  /// Resume a paused job: back to running if a slot is free, else queued
  /// (progress retained either way). A job held while queued
  /// (never attempted) resumes to queued, so [startNext] still
  /// owns starting it (and counting the attempt).
  void resume(String id) {
    final job = jobById(id);
    _require(job, {ExportJobState.paused}, 'resume');
    if (job._attempts == 0) {
      job._state = ExportJobState.queued;
      job._history.add('resumed-queued');
    } else if (runningCount < maxConcurrent) {
      job._state = ExportJobState.running;
      job._history.add('resumed');
    } else {
      job._state = ExportJobState.queued;
      job._history.add('resumed-queued');
    }
  }

  /// Re-queue a paused job whose encoder no longer exists
  /// (checkpoint pause on iOS, or a job interrupted by app
  /// restart): progress resets because resume re-encodes from
  /// the start, and [startNext] owns the next attempt count.
  /// Distinct from [resume], which continues a live suspended
  /// encoder and keeps progress.
  void requeuePaused(String id, {String reason = 'checkpoint'}) {
    final job = jobById(id);
    _require(job, {ExportJobState.paused}, 'requeue');
    job._state = ExportJobState.queued;
    job._progress = 0;
    job._pendingFileAction = PendingFileAction.deletePartial;
    job._history.add('requeued-$reason');
  }

  /// Cancel a queued/running/paused job. The partial must be deleted and
  /// must never reach the gallery.
  void cancel(String id) {
    final job = jobById(id);
    _require(
        job,
        {
          ExportJobState.queued,
          ExportJobState.running,
          ExportJobState.paused,
        },
        'cancel');
    job._state = ExportJobState.cancelled;
    job._pendingFileAction = PendingFileAction.deletePartial;
    job._history.add('cancelled');
  }

  /// Mark a running/paused job failed with a human-readable [reason].
  /// Partial is deleted; [ExportJob.canRetry] says whether [retry] is
  /// still available.
  void fail(String id, String reason) {
    final job = jobById(id);
    _require(job, {ExportJobState.running, ExportJobState.paused}, 'fail');
    if (reason.trim().isEmpty) {
      throw ArgumentError.value(reason, 'reason', 'must not be empty');
    }
    job._state = ExportJobState.failed;
    job._failureReason = reason;
    job._pendingFileAction = PendingFileAction.deletePartial;
    job._history.add('failed: $reason');
  }

  /// Re-queue a failed job if attempts remain. Progress resets (the
  /// partial was deleted; there is nothing to resume from).
  void retry(String id) {
    final job = jobById(id);
    _require(job, {ExportJobState.failed}, 'retry');
    if (!job.canRetry) {
      throw StateError('job ${job.id} has used all '
          '${job.maxAttempts} attempts; not retryable');
    }
    job._state = ExportJobState.queued;
    job._progress = 0;
    job._pendingFileAction = PendingFileAction.none;
    job._history.add('retry-queued');
  }

  /// Complete a running job: the ONLY transition that makes output
  /// gallery-visible, via temp -> final promotion. Requires progress to
  /// have reached 1.0 (an encoder that "finished" at 40% failed).
  void complete(String id) {
    final job = jobById(id);
    _require(job, {ExportJobState.running}, 'complete');
    if (job._progress < 1) {
      throw StateError('job ${job.id} cannot complete at progress '
          '${job._progress}; encoder did not finish');
    }
    job._state = ExportJobState.completed;
    job._pendingFileAction = PendingFileAction.promoteToFinalAndPublish;
    job._history.add('completed');
  }

  /// Platform layer confirms it performed [ExportJob.pendingFileAction].
  void acknowledgeFileAction(String id) {
    final job = jobById(id);
    job._pendingFileAction = PendingFileAction.none;
  }

  /// Remove terminal jobs (completed/cancelled/exhausted-failed) from
  /// the queue. Returns how many were removed.
  int pruneTerminal() {
    final before = _jobs.length;
    _jobs.removeWhere((j) => j.isTerminal);
    return before - _jobs.length;
  }
}
