import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

import '../editor/editor_controller.dart';

/// App-binary edit/export e2e self-test (slice C, blueprint 9.7).
///
/// Slice 15 proved iOS-sim/macOS/Windows binaries *launch*; this
/// proves those same binaries can *edit and export*: sample-clip
/// generate (bundled FFmpeg) -> split/trim -> text clip -> export
/// 720p MP4 -> ffprobe asserts (h264 1280x720 + AAC, duration
/// matches the trim). Driven only when CI sets
/// `TONGCUT_BINARY_E2E=1` (plus `TONGCUT_E2E_MARKER_FILE` and
/// `TONGCUT_E2E_WORK_DIR`); unset in every normal launch, no
/// behaviour change otherwise. The marker file gets one JSON line:
/// `{"ok":true,...}` or `{"ok":false,"error":...}` and the process
/// exit code matches. CI runner/simulator evidence only — a real
/// device run remains NOT RUN.
Future<int> runBinaryE2eSelfTest({String? markerPathOverride}) async {
  final markerPath =
      markerPathOverride ?? Platform.environment['TONGCUT_E2E_MARKER_FILE'];
  final workDirPath =
      Platform.environment['TONGCUT_E2E_WORK_DIR'] ??
      (markerPathOverride != null
          ? File(markerPathOverride).parent.path
          : '${Directory.systemTemp.path}/tongcut-binary-e2e');
  final steps = <String>[];
  Future<int> finish(bool ok, [String? error]) async {
    final payload = jsonEncode({
      'ok': ok,
      'steps': steps,
      'error': ?error,
      'platform': Platform.operatingSystem,
    });
    stdout.writeln('TONGCUT_BINARY_E2E $payload');
    await stdout.flush();
    if (markerPath != null && markerPath.isNotEmpty) {
      try {
        final marker = File(markerPath);
        await marker.parent.create(recursive: true);
        await marker.writeAsString('$payload\n', flush: true);
      } on Object {
        // Missing marker fails the CI step honestly.
      }
    }
    return ok ? 0 : 1;
  }

  // Progress marker: overwritten after each step so a CI hang
  // shows exactly where it stuck (final marker has ok:true;
  // progress markers never satisfy the CI grep).
  Future<void> progress(String at, [String? detail]) async {
    if (markerPath == null || markerPath.isEmpty) return;
    try {
      final marker = File(markerPath);
      await marker.parent.create(recursive: true);
      await marker.writeAsString(
        '${jsonEncode({'ok': false, 'progress': at, 'steps': steps, 'platform': Platform.operatingSystem, 'detail': ?detail})}\n',
        flush: true,
      );
    } on Object {
      // Diagnostics only; final marker decides.
    }
  }

  final controller = EditorController();
  try {
    await progress('start');
    final workDir = Directory(workDirPath);
    await workDir.create(recursive: true);
    controller.setCanvas(core.CanvasSettings.horizontal16x9());

    if (!await controller.addSampleClip()) {
      return await finish(false, 'addSampleClip: ${controller.status}');
    }
    steps.add('sample-import');
    await progress('sample-import');
    final original = controller.videoTrack!.clips.single;

    var timeline = controller.timeline.splitClip(
      original.id,
      const Duration(seconds: 2),
      newClipId: 'binary-e2e-tail',
    );
    timeline = timeline.trimClipEnd(
      'binary-e2e-tail',
      const Duration(seconds: -1),
    );
    controller.applyTimeline(timeline);
    if (controller.timeline.duration != const Duration(seconds: 5)) {
      return await finish(
        false,
        'trim duration ${controller.timeline.duration} != 5s',
      );
    }
    steps.add('split-trim');
    await progress('split-trim');

    controller.setPlayhead(const Duration(milliseconds: 200));
    if (Platform.isIOS) {
      // The bundled iOS FFmpeg has no libass/freetype deps yet, so
      // it has no drawtext filter: text burn-in export is refused
      // honestly in enqueueExports instead of hanging in-process
      // (PR #152 simulator evidence). The iOS binary e2e proves
      // sample -> split/trim -> export -> probe; text burn-in on
      // iOS remains NOT RUN until the ass deps are built for iOS.
      steps.add('text-skipped-ios-no-drawtext');
      await progress('text-skipped-ios-no-drawtext');
    } else if (controller.addTextClip(
          'TONGCUT BINARY E2E',
          duration: const Duration(milliseconds: 1600),
          bold: true,
        ) ==
        null) {
      return await finish(false, 'addTextClip: ${controller.status}');
    }
    if (!Platform.isIOS) {
      steps.add('text');
      await progress('text');
    }

    final outPath = '${workDir.path}/binary-e2e-export.mp4';
    // While the export runs, keep refreshing the progress marker
    // with the controller status + queue progress: a CI hang then
    // names where it stuck (planning vs encoding vs publish)
    // instead of just the last completed step. Diagnostics only;
    // the final marker still decides pass/fail.
    final heartbeat = Timer.periodic(const Duration(seconds: 10), (_) {
      unawaited(
        progress(
          'exporting',
          'status=${controller.status} '
              'overall=${controller.exportOverallProgress} '
              'active=${controller.exportQueueActive}',
        ),
      );
    });
    final bool ok;
    try {
      ok = await controller.exportTo(
        finalOutputPath: outPath,
        tier: ResolutionTier.p720,
      );
    } finally {
      heartbeat.cancel();
    }
    if (!ok) return await finish(false, 'export: ${controller.status}');
    if (!File(outPath).existsSync() || File(outPath).lengthSync() < 10000) {
      return await finish(false, 'export file missing/small');
    }
    if (File('$outPath.part').existsSync()) {
      return await finish(false, 'export left .part file');
    }
    steps.add('export');
    await progress('export');

    final probeJson = jsonDecode(
      await controller.gateway.probeJson(outPath),
    ) as Map<String, Object?>;
    final streams = (probeJson['streams'] as List).cast<Map<String, Object?>>();
    final video = streams.firstWhere((s) => s['codec_type'] == 'video');
    final audio = streams.firstWhere((s) => s['codec_type'] == 'audio');
    if (video['codec_name'] != 'h264' ||
        video['width'] != 1280 ||
        video['height'] != 720 ||
        audio['codec_name'] != 'aac') {
      return await finish(false, 'probe streams unexpected: $streams');
    }
    final probe = media.FfprobeParser.parse(
      await controller.gateway.probeJson(outPath),
    );
    final seconds = (probe.duration?.inMicroseconds ?? 0) / 1e6;
    if ((seconds - 5.0).abs() > 0.5) {
      return await finish(false, 'probe duration ${seconds}s != 5s');
    }
    steps.add('probe-assert');
    return await finish(true);
  } on Object catch (e) {
    return await finish(false, '$e');
  } finally {
    controller.dispose();
  }
}
