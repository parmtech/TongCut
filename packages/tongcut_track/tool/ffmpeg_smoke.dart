/// Real-FFmpeg smoke test: feeds synthetic testsrc2 clips through
/// the exact filter strings this package builds (deshake, own
/// stabilization plan chain, minterpolate conversion + slow-motion
/// chain, reverse, freeze) and probes the outputs with ffprobe.
///
/// This proves the filter strings parse and produce the expected
/// frame counts / durations / dimensions on synthetic content. It
/// does NOT prove stabilization or tracking quality on real footage
/// (NOT RUN — needs device footage + platform CV).
///
/// Run from the package root: dart run tool/ffmpeg_smoke.dart
library;

// ignore_for_file: avoid_print

import 'dart:io';
import 'dart:math' as math;

import 'package:tongcut_track/tongcut_track.dart';

class Probe {
  Probe(this.width, this.height, this.frames, this.durationSec);
  final int width;
  final int height;
  final int frames;
  final double durationSec;
}

Future<Probe> probe(String path) async {
  final result = await Process.run('ffprobe', [
    '-v',
    'error',
    '-count_frames',
    '-select_streams',
    'v:0',
    '-show_entries',
    'stream=width,height,nb_read_frames',
    '-show_entries',
    'format=duration',
    '-of',
    'default=noprint_wrappers=1',
    path,
  ]);
  if (result.exitCode != 0) {
    throw StateError('ffprobe failed for $path: ${result.stderr}');
  }
  final fields = <String, String>{};
  for (final line in (result.stdout as String).split('\n')) {
    final eq = line.indexOf('=');
    if (eq > 0) fields[line.substring(0, eq)] = line.substring(eq + 1);
  }
  return Probe(
    int.parse(fields['width']!),
    int.parse(fields['height']!),
    int.parse(fields['nb_read_frames']!),
    double.parse(fields['duration']!),
  );
}

Future<int> runFfmpeg(String label, List<String> args) async {
  final watch = Stopwatch()..start();
  final result = await Process.run('ffmpeg', ['-hide_banner', '-y', ...args]);
  watch.stop();
  if (result.exitCode != 0) {
    print('FAIL $label: ffmpeg exit ${result.exitCode}');
    print(result.stderr);
    exit(1);
  }
  return watch.elapsedMilliseconds;
}

int failures = 0;

void check(
  String label,
  Probe actual, {
  required int width,
  required int height,
  required int frames,
  required double durationSec,
  int frameTolerance = 2,
  double durationTolerance = 0.15,
  required int elapsedMs,
}) {
  final ok = actual.width == width &&
      actual.height == height &&
      (actual.frames - frames).abs() <= frameTolerance &&
      (actual.durationSec - durationSec).abs() <= durationTolerance;
  if (!ok) failures++;
  print(
    '${ok ? 'PASS' : 'FAIL'} $label: '
    '${actual.width}x${actual.height} frames=${actual.frames} '
    '(expect ~$frames) duration=${actual.durationSec.toStringAsFixed(3)}s '
    '(expect ~${durationSec}s) ffmpeg=${elapsedMs}ms',
  );
}

Future<void> main() async {
  final buildDir = Directory('build');
  await buildDir.create(recursive: true);
  String out(String name) => 'build/$name';

  final version = await Process.run('ffmpeg', ['-version']);
  print((version.stdout as String).split('\n').first);

  // Synthetic shaky clip: crop window wandering sinusoidally over a
  // larger testsrc2 frame.
  const shakyCrop =
      "crop=320:240:x='16+10*sin(2*PI*t*2.5)':y='16+7*cos(2*PI*t*3.1)'";
  const shakySource = 'testsrc2=size=352x272:rate=30:duration=2';

  // 1. deshake (fallback route) on shaky clip.
  final deshake = const DeshakeSettings().ffmpegFilter();
  print('deshake filter: $deshake');
  var ms = await runFfmpeg('deshake', [
    '-f',
    'lavfi',
    '-i',
    shakySource,
    '-vf',
    '$shakyCrop,$deshake',
    '-c:v',
    'libx264',
    '-pix_fmt',
    'yuv420p',
    out('smoke_deshake.mp4'),
  ]);
  check(
    'deshake shaky testsrc2 320x240 30fps 2s',
    await probe(out('smoke_deshake.mp4')),
    width: 320,
    height: 240,
    frames: 60,
    durationSec: 2,
    elapsedMs: ms,
  );

  // 2. Own transform-based plan chain on the same shaky clip, from
  // synthetic sinusoidal FrameMotion matching the crop wander.
  final motions = <FrameMotion>[
    for (var i = 0; i < 60; i++)
      FrameMotion(
        time: Duration(microseconds: (i * 1000000 / 30).round()),
        dx: i == 0
            ? 0
            : -10 *
                (math.sin(2 * math.pi * (i / 30) * 2.5) -
                    math.sin(2 * math.pi * ((i - 1) / 30) * 2.5)),
        dy: i == 0
            ? 0
            : -7 *
                (math.cos(2 * math.pi * (i / 30) * 3.1) -
                    math.cos(2 * math.pi * ((i - 1) / 30) * 3.1)),
      ),
  ];
  final plan = planStabilization(
    motions: motions,
    frameWidth: 320,
    frameHeight: 240,
  );
  final chain = plan.ffmpegFilterChain();
  print(
    'own plan: requiredZoom=${plan.requiredZoom.toStringAsFixed(4)} '
    'appliedZoom=${plan.appliedZoom.toStringAsFixed(4)} '
    'crop=${plan.cropWidth}x${plan.cropHeight} '
    'maxCorrectionPx=${plan.maxCorrectionPx.toStringAsFixed(2)} '
    'warnings=${plan.warnings}',
  );
  print('own plan chain: $chain');
  ms = await runFfmpeg('own-plan', [
    '-f',
    'lavfi',
    '-i',
    shakySource,
    '-vf',
    '$shakyCrop,$chain',
    '-c:v',
    'libx264',
    '-pix_fmt',
    'yuv420p',
    out('smoke_own_plan.mp4'),
  ]);
  check(
    'own stabilization plan chain shaky testsrc2',
    await probe(out('smoke_own_plan.mp4')),
    width: 320,
    height: 240,
    frames: 60,
    durationSec: 2,
    elapsedMs: ms,
  );

  // 3. minterpolate frame-rate conversion 15 -> 60 fps.
  final convert = OpticalFlowSettings.balanced.frameRateConversionFilter(
    60,
    sourceFps: 15,
    clipDuration: const Duration(seconds: 2),
  );
  print('minterpolate filter: $convert');
  ms = await runFfmpeg('minterpolate', [
    '-f',
    'lavfi',
    '-i',
    'testsrc2=size=320x240:rate=15:duration=2',
    '-vf',
    convert,
    '-c:v',
    'libx264',
    '-pix_fmt',
    'yuv420p',
    out('smoke_minterp.mp4'),
  ]);
  check(
    'minterpolate 15->60fps 2s',
    await probe(out('smoke_minterp.mp4')),
    width: 320,
    height: 240,
    frames: 120,
    durationSec: 2,
    elapsedMs: ms,
  );

  // 4. Optical-flow slow motion: 2x slower, 30fps out, 1s -> 2s.
  final slowChain = OpticalFlowSettings.balanced.slowMotionFilterChain(
    slowFactor: 2,
    outputFps: 30,
    sourceFps: 30,
    clipDuration: const Duration(seconds: 1),
  );
  print('slow-mo chain: $slowChain');
  final cost = estimateSlowMotionCost(
    clipDuration: const Duration(seconds: 1),
    sourceFps: 30,
    slowFactor: 2,
    outputFps: 30,
    frameWidth: 320,
    frameHeight: 240,
  );
  print(
    'slow-mo cost estimate: synthesized=${cost.synthesizedFrames} '
    'megapixelFrames=${cost.megapixelFrames.toStringAsFixed(2)} '
    'relative=${cost.relativeCost.toStringAsFixed(4)} tier=${cost.tier}',
  );
  ms = await runFfmpeg('slowmo', [
    '-f',
    'lavfi',
    '-i',
    'testsrc2=size=320x240:rate=30:duration=1',
    '-vf',
    slowChain,
    '-c:v',
    'libx264',
    '-pix_fmt',
    'yuv420p',
    out('smoke_slowmo.mp4'),
  ]);
  check(
    'optical-flow slow-mo 2x (1s -> 2s @30fps)',
    await probe(out('smoke_slowmo.mp4')),
    width: 320,
    height: 240,
    frames: 60,
    durationSec: 2,
    elapsedMs: ms,
  );

  // 5. Reverse (video+audio graph).
  const reverse = ReverseSettings();
  ms = await runFfmpeg('reverse', [
    '-f',
    'lavfi',
    '-i',
    'testsrc2=size=320x240:rate=30:duration=1',
    '-f',
    'lavfi',
    '-i',
    'sine=frequency=440:duration=1',
    '-filter_complex',
    reverse.filterComplexGraph(hasAudio: true, audioInput: 1),
    '-map',
    '[vout]',
    '-map',
    '[aout]',
    '-c:v',
    'libx264',
    '-pix_fmt',
    'yuv420p',
    '-c:a',
    'aac',
    out('smoke_reverse.mp4'),
  ]);
  check(
    'reverse 1s @30fps',
    await probe(out('smoke_reverse.mp4')),
    width: 320,
    height: 240,
    frames: 30,
    durationSec: 1,
    elapsedMs: ms,
  );

  // 6. Freeze: hold frame at 1s for 1s in a 2s clip -> 3s.
  const freeze = FreezeSettings(
    at: Duration(seconds: 1),
    holdDuration: Duration(seconds: 1),
    fps: 30,
  );
  ms = await runFfmpeg('freeze', [
    '-f',
    'lavfi',
    '-i',
    'testsrc2=size=320x240:rate=30:duration=2',
    '-filter_complex',
    freeze.filterComplexGraph(clipDuration: const Duration(seconds: 2)),
    '-map',
    '[vout]',
    '-c:v',
    'libx264',
    '-pix_fmt',
    'yuv420p',
    out('smoke_freeze.mp4'),
  ]);
  check(
    'freeze at 1s hold 1s (2s -> 3s @30fps)',
    await probe(out('smoke_freeze.mp4')),
    width: 320,
    height: 240,
    frames: 90,
    durationSec: 3,
    elapsedMs: ms,
  );

  print(failures == 0 ? 'SMOKE RESULT: PASS' : 'SMOKE RESULT: FAIL');
  exitCode = failures == 0 ? 0 : 1;
}
