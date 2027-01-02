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
/// generate (bundled FFmpeg) -> split/trim -> complex timeline
/// (text + late caption + word sticker + shape sticker, slice E)
/// -> export 720p MP4 -> ffprobe asserts (h264 1280x720 + AAC,
/// duration matches the trim) + burned-text frame check. On iOS
/// this is the simulator proof that text burns in without
/// drawtext (pre-rendered overlay) and that a complex graph does
/// not hang the in-process encoder. Driven only when CI sets
/// `TONGCUT_BINARY_E2E=1` (plus `TONGCUT_E2E_MARKER_FILE` and
/// `TONGCUT_E2E_WORK_DIR`); unset in every normal launch, no
/// behaviour change otherwise. The marker file gets one JSON line:
/// `{"ok":true,...}` or `{"ok":false,"error":...}` and the process
/// exit code matches. CI runner/simulator evidence only — a real
/// device run remains NOT RUN.
/// Overall bound for the whole self-test (slice K, 9.7). The iOS
/// in-process export already has a 90s stall watchdog in the
/// gateway, but sample-generate/probe/frame steps and any future
/// step must not hang a CI job unbounded either: on timeout the
/// marker is written `ok:false` naming the bound and the caller
/// exits the process, so a hang is a bounded, honest failure with
/// the heartbeat progress marker showing where it stuck — never a
/// silent job-timeout kill. Override with
/// `TONGCUT_E2E_TIMEOUT_SECONDS` (CI simulator gate sets 300).
Duration binaryE2eTimeout({Map<String, String>? environment}) {
  final raw =
      (environment ?? Platform.environment)['TONGCUT_E2E_TIMEOUT_SECONDS'];
  final seconds = int.tryParse(raw ?? '');
  if (seconds == null || seconds <= 0) {
    return const Duration(seconds: 240);
  }
  return Duration(seconds: seconds);
}

Future<int> runBinaryE2eSelfTest({String? markerPathOverride}) async {
  final timeout = binaryE2eTimeout();
  try {
    return await _runBinaryE2eSelfTest(markerPathOverride: markerPathOverride)
        .timeout(timeout);
  } on TimeoutException {
    final markerPath =
        markerPathOverride ?? Platform.environment['TONGCUT_E2E_MARKER_FILE'];
    // Preserve the last heartbeat progress detail in the failure
    // marker: it names the step that hung.
    var lastProgress = '';
    if (markerPath != null && markerPath.isNotEmpty) {
      try {
        lastProgress = await File(markerPath).readAsString();
      } on Object {
        // No progress marker written yet.
      }
    }
    final payload = jsonEncode({
      'ok': false,
      'error':
          'binary e2e timed out after ${timeout.inSeconds}s '
          '(bounded failure, slice K 9.7); last progress: '
          '${lastProgress.trim()}',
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
    return 1;
  }
}

Future<int> _runBinaryE2eSelfTest({String? markerPathOverride}) async {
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

    // Complex timeline (slice E): text early, caption + stickers
    // late — late secondaries are the framesync/hang shape.
    controller.setPlayhead(const Duration(milliseconds: 200));
    if (controller.addTextClip(
          'TONGCUT BINARY E2E',
          duration: const Duration(milliseconds: 1600),
          bold: true,
        ) ==
        null) {
      return await finish(false, 'addTextClip: ${controller.status}');
    }
    steps.add('text');
    await progress('text');
    controller.setPlayhead(const Duration(milliseconds: 3400));
    if (controller.addCaptionClip(
          'Late caption',
          duration: const Duration(milliseconds: 1400),
        ) ==
        null) {
      return await finish(false, 'addCaptionClip: ${controller.status}');
    }
    steps.add('caption-late');
    await progress('caption-late');
    // Word + shape stickers share one sticker track, so they must
    // not overlap: placement appends after an occupied range,
    // which would extend the timeline past the 5s trim (the
    // first CI run exported 5.8s for exactly that reason).
    controller.setPlayhead(const Duration(milliseconds: 2800));
    controller.addShapeStickerClip(
      shapeId: 'burst',
      duration: const Duration(milliseconds: 1000),
    );
    controller.setPlayhead(const Duration(milliseconds: 3900));
    controller.addStickerClip(
      stickerId: 'word-wow',
      content: 'WOW',
      fontId: 'bebas-neue',
      duration: const Duration(milliseconds: 1000),
    );
    if (controller.timeline.duration != const Duration(seconds: 5)) {
      return await finish(
        false,
        'complex timeline duration ${controller.timeline.duration} != 5s',
      );
    }
    steps.add('stickers-late');
    await progress('stickers-late');

    final outPath = '${workDir.path}/binary-e2e-export.mp4';
    // While the export runs, keep refreshing the progress marker
    // with the controller status + queue progress: a CI hang then
    // names where it stuck (planning vs encoding vs publish)
    // instead of just the last completed step. Diagnostics only;
    // the final marker still decides pass/fail.
    final exportStartedAt = DateTime.now();
    final heartbeat = Timer.periodic(const Duration(seconds: 10), (_) {
      unawaited(
        progress(
          'exporting',
          'status=${controller.status} '
              'overall=${controller.exportOverallProgress} '
              'active=${controller.exportQueueActive} '
              'elapsed=${DateTime.now().difference(exportStartedAt).inSeconds}s',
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
    // Burned-text frame check: extract a frame inside the text
    // window; it must be a real PNG of non-trivial size. (Pixel
    // text assertion lives in the host slice-E test; here the
    // proof is the complex export completing + probing clean on
    // the real binary/simulator.)
    final frame = await controller.gateway.extractFrame(
      outPath,
      at: const Duration(seconds: 1),
      maxWidth: 640,
    );
    if (frame == null || frame.length < 2000) {
      return await finish(
        false,
        'text-window frame extract failed (${frame?.length} bytes)',
      );
    }
    steps.add('text-frame');
    return await finish(true);
  } on Object catch (e) {
    return await finish(false, '$e');
  } finally {
    controller.dispose();
  }
}
