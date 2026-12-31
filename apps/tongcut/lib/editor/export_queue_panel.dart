import 'package:material_ui/material_ui.dart';
import 'package:tongcut_export/tongcut_export.dart';

import '../design/tokens.dart';
import 'editor_controller.dart';
import '../l10n/app_locale.dart';

/// Export queue panel (export-completion slice): every queued /
/// running / paused / finished job with its real progress and
/// pause / resume / cancel / retry controls, plus the honest
/// background guarantee for this platform. Jobs encode a
/// snapshot taken when queued, so editing can continue.
class ExportQueuePanel extends StatelessWidget {
  const ExportQueuePanel({super.key, required this.controller});

  final EditorController controller;

  String _stateLabel(ExportJob job) => switch (job.state) {
    ExportJobState.queued => 'Queued',
    ExportJobState.running => 'Exporting ${(job.progress * 100).round()}%',
    ExportJobState.paused =>
      controller.exportJobRestartsOnResume(job.id)
          ? 'Paused — resume re-encodes from the start'
          : job.attempts == 0
          ? 'Held (will not start until resumed)'
          : 'Paused at ${(job.progress * 100).round()}%',
    ExportJobState.completed => 'Complete',
    ExportJobState.failed => 'Failed: ${job.failureReason ?? 'unknown'}',
    ExportJobState.cancelled => 'Cancelled',
  };

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final jobs = controller.exportQueue.jobs;
        final active = jobs.where(
          (j) =>
              j.state == ExportJobState.queued ||
              j.state == ExportJobState.running ||
              j.state == ExportJobState.paused,
        );
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(TcSpacing.md),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.t('Export queue'),
                        style: TcType.title,
                      ),
                    ),
                    if (jobs.any((j) => j.isTerminal))
                      TextButton(
                        key: const Key('export-queue-clear'),
                        onPressed: controller.clearFinishedExports,
                        child: Text(context.t('Clear finished')),
                      ),
                    if (active.isNotEmpty)
                      TextButton(
                        key: const Key('export-queue-cancel-all'),
                        onPressed: controller.cancelAllExports,
                        child: Text(context.t('Cancel all')),
                      ),
                  ],
                ),
                Text(
                  controller.exportBackgroundLabel,
                  key: const Key('export-queue-background-note'),
                  style: TcType.caption,
                ),
                Text(
                  context.t(
                    'Jobs encode the project as it was when queued; you can keep editing. One encode runs at a time.',
                  ),
                  style: TcType.caption,
                ),
                Text(
                  controller.exportPauseModeLabel,
                  key: const Key('export-queue-pause-note'),
                  style: TcType.caption,
                ),
                if (controller.exportQueueRestoreError != null)
                  Text(
                    controller.exportQueueRestoreError!,
                    key: const Key('export-queue-restore-error'),
                    style: TcType.caption,
                  ),
                const SizedBox(height: TcSpacing.sm),
                if (jobs.isEmpty)
                  Text(
                    context.t('No exports queued yet.'),
                    key: Key('export-queue-empty'),
                    style: TcType.body,
                  )
                else ...[
                  LinearProgressIndicator(
                    key: const Key('export-queue-overall'),
                    value: controller.exportOverallProgress,
                  ),
                  const SizedBox(height: TcSpacing.sm),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final job in jobs) _jobTile(context, job),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _jobTile(BuildContext context, ExportJob job) {
    final coverAt = controller.coverAtForJob(job.id);
    final running = job.state == ExportJobState.running;
    final pauseRunningRefused =
        running && !controller.runningExportPauseSupported;
    return ListTile(
      key: Key('export-job-${job.id}'),
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        job.preset.isImage
            ? Icons.image_outlined
            : job.preset.isAudioOnly
            ? Icons.audiotrack_outlined
            : Icons.movie_outlined,
      ),
      title: Text(
        coverAt != null
            ? 'Cover at ${(coverAt.inMilliseconds / 1000).toStringAsFixed(1)}s · '
                  '${job.preset.label}'
            : job.preset.label,
        style: TcType.body,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${_stateLabel(job)}\n${job.finalOutputPath}',
            style: TcType.caption,
          ),
          if (running || job.state == ExportJobState.paused)
            LinearProgressIndicator(value: job.progress),
          if (pauseRunningRefused)
            Text(
              context.t(
                'Running export cannot be paused on this platform (encoder cannot be suspended); queued jobs can be held.',
              ),
              style: TcType.caption,
            ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (job.state == ExportJobState.queued ||
              (running && controller.runningExportPauseSupported))
            IconButton(
              key: Key('export-job-pause-${job.id}'),
              tooltip: running
                  ? context.t('Pause export')
                  : context.t('Hold (do not start yet)'),
              icon: const Icon(Icons.pause_circle_outline),
              onPressed: () => controller.pauseExportJob(job.id),
            ),
          if (job.state == ExportJobState.paused)
            IconButton(
              key: Key('export-job-resume-${job.id}'),
              tooltip: context.t('Resume export'),
              icon: const Icon(Icons.play_circle_outline),
              onPressed: () => controller.resumeExportJob(job.id),
            ),
          if (job.canRetry)
            IconButton(
              key: Key('export-job-retry-${job.id}'),
              tooltip: context.t('Retry export'),
              icon: const Icon(Icons.replay_outlined),
              onPressed: () => controller.retryExportJob(job.id),
            ),
          if (job.state == ExportJobState.queued ||
              running ||
              job.state == ExportJobState.paused)
            IconButton(
              key: Key('export-job-cancel-${job.id}'),
              tooltip: context.t('Cancel export'),
              icon: const Icon(Icons.cancel_outlined),
              onPressed: () => controller.cancelExportJob(job.id),
            ),
        ],
      ),
    );
  }
}

/// Opens the export queue panel as a modal sheet.
void showExportQueuePanel(BuildContext context, EditorController controller) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.75,
      child: ExportQueuePanel(controller: controller),
    ),
  );
}
