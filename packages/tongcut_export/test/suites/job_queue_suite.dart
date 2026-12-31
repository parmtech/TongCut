import 'package:tongcut_export/tongcut_export.dart';

import '../harness.dart';

ExportJob job(String id, {int priority = 0, int maxAttempts = 3}) => ExportJob(
      id: id,
      preset: ExportPreset(id: 'p_$id', label: 'preset $id'),
      inputPath: 'in_$id.mp4',
      finalOutputPath: '/gallery/out_$id.mp4',
      priority: priority,
      maxAttempts: maxAttempts,
    );

void runJobQueueSuite(Harness h) {
  h.test('temp path is final + .part; extension must match container', () {
    final j = job('a');
    h.expectEq(j.tempOutputPath, '/gallery/out_a.mp4.part');
    h.expectThrows<ArgumentError>(() => ExportJob(
          id: 'b',
          preset: ExportPreset(id: 'p', label: 'p'),
          inputPath: 'in.mp4',
          finalOutputPath: '/gallery/out.mov', // preset is mp4
        ));
  });

  h.test('happy path: queued -> running -> progress -> completed', () {
    final q = ExportQueue();
    q.enqueue(job('a'));
    h.expectEq(q.jobById('a').state, ExportJobState.queued);
    h.expectFalse(q.jobById('a').galleryVisible);
    final started = q.startNext();
    h.expectEq(started.length, 1);
    h.expectEq(q.jobById('a').attempts, 1);
    q.updateProgress('a', 0.5);
    h.expectFalse(
        q.jobById('a').galleryVisible, 'partial must not be in gallery');
    q.updateProgress('a', 1);
    h.expectFalse(
        q.jobById('a').galleryVisible, 'progress 1.0 alone does not publish');
    q.complete('a');
    h.expectEq(q.jobById('a').state, ExportJobState.completed);
    h.expectTrue(q.jobById('a').galleryVisible);
    h.expectEq(q.jobById('a').pendingFileAction,
        PendingFileAction.promoteToFinalAndPublish);
    q.acknowledgeFileAction('a');
    h.expectEq(q.jobById('a').pendingFileAction, PendingFileAction.none);
    h.expectEq(q.overallProgress, 1);
    h.expectFalse(q.hasActiveWork);
  });

  h.test('complete before progress 1.0 is refused', () {
    final q = ExportQueue()..enqueue(job('a'));
    q.startNext();
    q.updateProgress('a', 0.4);
    h.expectThrows<StateError>(() => q.complete('a'));
    h.expectFalse(q.jobById('a').galleryVisible);
  });

  h.test('progress validation: range, regression, wrong state', () {
    final q = ExportQueue()..enqueue(job('a'));
    h.expectThrows<StateError>(
        () => q.updateProgress('a', 0.1), 'queued job has no progress');
    q.startNext();
    h.expectThrows<ArgumentError>(() => q.updateProgress('a', -0.1));
    h.expectThrows<ArgumentError>(() => q.updateProgress('a', 1.1));
    h.expectThrows<ArgumentError>(() => q.updateProgress('a', double.nan));
    q.updateProgress('a', 0.6);
    h.expectThrows<ArgumentError>(
        () => q.updateProgress('a', 0.5), 'regression');
    q.updateProgress('a', 0.6); // same value is fine
    h.expectEq(q.jobById('a').progress, 0.6);
  });

  h.test('pause/resume retains progress; illegal transitions throw', () {
    final q = ExportQueue()..enqueue(job('a'));
    // Export-completion slice: a queued job can be held (paused)
    // before it starts; resume returns it to queued.
    q.pause('a');
    h.expectEq(q.jobById('a').state, ExportJobState.paused);
    q.resume('a');
    h.expectEq(q.jobById('a').state, ExportJobState.queued);
    h.expectThrows<StateError>(() => q.resume('a'));
    q.startNext();
    q.updateProgress('a', 0.3);
    q.pause('a');
    h.expectEq(q.jobById('a').state, ExportJobState.paused);
    h.expectThrows<StateError>(() => q.updateProgress('a', 0.4));
    h.expectThrows<StateError>(() => q.complete('a'));
    q.resume('a');
    h.expectEq(q.jobById('a').state, ExportJobState.running);
    h.expectEq(q.jobById('a').progress, 0.3);
    h.expectEq(q.jobById('a').attempts, 1, 'resume is not a new attempt');
  });

  h.test('cancel from queued/running/paused deletes partial, no gallery', () {
    for (final stage in ['queued', 'running', 'paused']) {
      final q = ExportQueue()..enqueue(job('a'));
      if (stage != 'queued') q.startNext();
      if (stage == 'paused') q.pause('a');
      q.cancel('a');
      final j = q.jobById('a');
      h.expectEq(j.state, ExportJobState.cancelled, stage);
      h.expectFalse(j.galleryVisible, stage);
      h.expectEq(j.pendingFileAction, PendingFileAction.deletePartial);
      h.expectTrue(j.isTerminal);
    }
    final q = ExportQueue()..enqueue(job('a'));
    q.startNext();
    q.updateProgress('a', 1);
    q.complete('a');
    h.expectThrows<StateError>(() => q.cancel('a'), 'completed cannot cancel');
  });

  h.test('failure + retry until attempts exhausted', () {
    final q = ExportQueue()..enqueue(job('a', maxAttempts: 2));
    q.startNext();
    q.updateProgress('a', 0.7);
    q.fail('a', 'encoder died');
    var j = q.jobById('a');
    h.expectEq(j.state, ExportJobState.failed);
    h.expectEq(j.failureReason, 'encoder died');
    h.expectEq(j.pendingFileAction, PendingFileAction.deletePartial);
    h.expectFalse(j.galleryVisible);
    h.expectTrue(j.canRetry);
    h.expectFalse(j.isTerminal);
    q.retry('a');
    j = q.jobById('a');
    h.expectEq(j.state, ExportJobState.queued);
    h.expectEq(j.progress, 0, 'partial deleted: progress resets');
    q.startNext();
    h.expectEq(j.attempts, 2);
    q.fail('a', 'encoder died again');
    h.expectFalse(j.canRetry);
    h.expectTrue(j.isTerminal);
    h.expectThrows<StateError>(() => q.retry('a'));
    h.expectTrue(j.history.any((e) => e.contains('encoder died again')));
  });

  h.test('fail requires a reason and a running/paused job', () {
    final q = ExportQueue()..enqueue(job('a'));
    h.expectThrows<StateError>(() => q.fail('a', 'nope'));
    q.startNext();
    h.expectThrows<ArgumentError>(() => q.fail('a', '  '));
  });

  h.test('one at a time by default; priority then FIFO', () {
    final q = ExportQueue();
    q.enqueue(job('low'));
    q.enqueue(job('high', priority: 10));
    q.enqueue(job('mid', priority: 5));
    var started = q.startNext();
    h.expectEq(started.single.id, 'high');
    h.expectEq(q.startNext().length, 0, 'slot full');
    q.updateProgress('high', 1);
    q.complete('high');
    started = q.startNext();
    h.expectEq(started.single.id, 'mid');
    // FIFO within equal priority:
    final q2 = ExportQueue()
      ..enqueue(job('first'))
      ..enqueue(job('second'));
    h.expectEq(q2.startNext().single.id, 'first');
  });

  h.test('maxConcurrent allows parallel jobs; resume queues when full', () {
    final q = ExportQueue(maxConcurrent: 2)
      ..enqueue(job('a'))
      ..enqueue(job('b'))
      ..enqueue(job('c'));
    h.expectEq(q.startNext().length, 2);
    q.pause('a');
    h.expectEq(q.startNext().single.id, 'c');
    q.resume('a'); // both slots busy again
    h.expectEq(q.jobById('a').state, ExportJobState.queued);
    h.expectTrue(q.jobById('a').history.contains('resumed-queued'));
  });

  h.test('duplicate id / duplicate active output refused', () {
    final q = ExportQueue()..enqueue(job('a'));
    h.expectThrows<ArgumentError>(() => q.enqueue(job('a')));
    final clash = ExportJob(
      id: 'other',
      preset: ExportPreset(id: 'p', label: 'p'),
      inputPath: 'in.mp4',
      finalOutputPath: '/gallery/out_a.mp4',
    );
    h.expectThrows<ArgumentError>(() => q.enqueue(clash));
    // After the first job is cancelled, its output path is free again.
    q.cancel('a');
    q.enqueue(clash);
    h.expectEq(q.jobs.length, 2);
  });

  h.test('overallProgress ignores cancelled, counts completed as 1', () {
    final q = ExportQueue(maxConcurrent: 3)
      ..enqueue(job('a'))
      ..enqueue(job('b'))
      ..enqueue(job('c'));
    q.startNext();
    q.updateProgress('a', 1);
    q.complete('a');
    q.updateProgress('b', 0.5);
    q.cancel('c');
    h.expectClose(q.overallProgress, 0.75, 1e-9);
    h.expectEq(ExportQueue().overallProgress, 0);
  });

  h.test('pruneTerminal removes only terminal jobs', () {
    final q = ExportQueue(maxConcurrent: 3)
      ..enqueue(job('a'))
      ..enqueue(job('b'))
      ..enqueue(job('c', maxAttempts: 1));
    q.startNext();
    q.updateProgress('a', 1);
    q.complete('a');
    q.cancel('b');
    q.fail('c', 'boom'); // maxAttempts 1 -> terminal
    q.enqueue(job('d'));
    h.expectEq(q.pruneTerminal(), 3);
    h.expectEq(q.jobs.single.id, 'd');
  });

  h.test('restored job + checkpoint requeue (slice B)', () {
    final restored = ExportJob.restored(
      id: 'r',
      preset: ExportPreset(id: 'p_r', label: 'preset r'),
      inputPath: 'in_r.mp4',
      finalOutputPath: '/gallery/out_r.mp4',
      state: ExportJobState.paused,
      attempts: 1,
      progress: 0.4,
    );
    final q = ExportQueue()..enqueue(restored);
    h.expectEq(restored.state, ExportJobState.paused);
    h.expectEq(restored.attempts, 1);
    q.requeuePaused('r', reason: 'checkpoint-resume');
    h.expectEq(restored.state, ExportJobState.queued);
    h.expectEq(restored.progress, 0);
    h.expectEq(restored.pendingFileAction, PendingFileAction.deletePartial);
    q.startNext();
    h.expectEq(restored.attempts, 2);
    h.expectThrows<ArgumentError>(() => ExportJob.restored(
          id: 'x',
          preset: ExportPreset(id: 'p_x', label: 'preset x'),
          inputPath: 'in_x.mp4',
          finalOutputPath: '/gallery/out_x.mp4',
          state: ExportJobState.running,
          attempts: 1,
          progress: 0,
        ));
  });

  h.test('unknown job id throws', () {
    final q = ExportQueue();
    h.expectThrows<ArgumentError>(() => q.pause('nope'));
  });
}
