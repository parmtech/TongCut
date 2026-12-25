/// Real-FFmpeg smoke for the S11 transition builder.
///
/// Generates two lavfi colour clips (red, blue; 2s each, 320x240@30,
/// with sine-tone audio), joins them with the builder's own
/// xfade+acrossfade filter graph (0.5s fade), encodes H.264/AAC MP4,
/// probes it with ffprobe, and extracts frames before/during/after the
/// transition to verify the pixels actually crossfade (red -> purple
/// mix -> blue). Writes build/xfade-smoke.mp4 and build/ffmpeg-smoke.log.
///
/// Run from the package root: dart run tool/ffmpeg_smoke.dart
/// Optical flow is S14 and is NOT exercised here.
library;

// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'package:tongcut_motion/tongcut_motion.dart';

Future<ProcessResult> _run(
  String executable,
  List<String> args,
  StringBuffer log,
) async {
  log.writeln('\$ $executable ${args.join(' ')}');
  final result = await Process.run(executable, args);
  final stdout = result.stdout.toString().trim();
  final stderr = result.stderr.toString().trim();
  if (stdout.isNotEmpty) log.writeln(stdout);
  if (stderr.isNotEmpty) log.writeln(stderr);
  log.writeln('[exit ${result.exitCode}]');
  return result;
}

void _check(bool condition, String label, StringBuffer log) {
  log.writeln('${condition ? 'OK  ' : 'FAIL'} $label');
  if (!condition) {
    throw StateError('smoke check failed: $label');
  }
}

/// Average RGB of one frame at [atSeconds], via rawvideo pipe.
Future<List<double>> _frameAverageRgb(
  String mp4,
  double atSeconds,
  StringBuffer log,
) async {
  final result = await Process.run(
    'ffmpeg',
    <String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-ss',
      atSeconds.toString(),
      '-i',
      mp4,
      '-frames:v',
      '1',
      '-f',
      'rawvideo',
      '-pix_fmt',
      'rgb24',
      '-',
    ],
    stdoutEncoding: null, // raw RGB bytes, not text
  );
  if (result.exitCode != 0) {
    throw StateError('frame extract at ${atSeconds}s failed: ${result.stderr}');
  }
  final bytes = result.stdout as List<int>;
  if (bytes.isEmpty || bytes.length % 3 != 0) {
    throw StateError('frame extract at ${atSeconds}s: ${bytes.length} bytes');
  }
  var r = 0.0;
  var g = 0.0;
  var b = 0.0;
  final pixels = bytes.length ~/ 3;
  for (var i = 0; i < bytes.length; i += 3) {
    r += bytes[i];
    g += bytes[i + 1];
    b += bytes[i + 2];
  }
  final average = <double>[r / pixels, g / pixels, b / pixels];
  log.writeln(
    'frame @ ${atSeconds}s avg RGB = '
    '${average.map((v) => v.toStringAsFixed(1)).join(', ')}',
  );
  return average;
}

Future<void> main() async {
  final log = StringBuffer()
    ..writeln('TongCut S11 ffmpeg xfade smoke')
    ..writeln('date: ${DateTime.now().toIso8601String()}');
  final buildDir = Directory('build');
  await buildDir.create(recursive: true);
  final mp4 = '${buildDir.path}/xfade-smoke.mp4';
  var failed = false;
  try {
    final version = await _run('ffmpeg', <String>['-version'], log);
    _check(version.exitCode == 0, 'ffmpeg present', log);

    // The filter graph under test comes from the package builder itself.
    final plan = planTransitionChain(
      clipDurationsSeconds: <double>[2, 2],
      transitions: <TransitionInstance>[
        transitionPresetById('tong-fade').instantiate(),
      ],
    );
    log
      ..writeln('filter_complex: ${plan.filterComplex}')
      ..writeln('offsets: ${plan.offsetsSeconds}')
      ..writeln('planned total duration: ${plan.totalDurationSeconds}s')
      ..writeln('warnings: ${plan.warnings}');
    _check(plan.isExact, 'fade plan is exact (no warnings)', log);
    _check(
      (plan.totalDurationSeconds - 3.5).abs() < 1e-9,
      'planned duration 2+2-0.5 = 3.5s',
      log,
    );

    final encode = await _run(
        'ffmpeg',
        <String>[
          '-hide_banner',
          '-y',
          '-f',
          'lavfi',
          '-i',
          'color=c=red:s=320x240:r=30:d=2',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=440:sample_rate=48000:duration=2',
          '-f',
          'lavfi',
          '-i',
          'color=c=blue:s=320x240:r=30:d=2',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=880:sample_rate=48000:duration=2',
          // Builder labels assume clip i is input i with :v/:a. Here video
          // and audio are separate lavfi inputs (0:v,1:a,2:v,3:a), so remap
          // the builder labels onto the real input indices.
          '-filter_complex',
          plan.filterComplex
              .replaceAll('[1:v]', '[2:v]')
              .replaceAll('[1:a]', '[3:a]')
              .replaceAll('[0:a]', '[1:a]'),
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
          mp4,
        ],
        log);
    _check(encode.exitCode == 0, 'ffmpeg xfade encode exit 0', log);
    _check(File(mp4).existsSync(), 'output mp4 exists', log);
    log.writeln('output size: ${File(mp4).lengthSync()} bytes');

    final probe = await _run(
        'ffprobe',
        <String>[
          '-hide_banner',
          '-v',
          'error',
          '-show_entries',
          'format=duration:stream=codec_type,codec_name,width,height',
          '-of',
          'json',
          mp4,
        ],
        log);
    _check(probe.exitCode == 0, 'ffprobe exit 0', log);
    final probeJson =
        jsonDecode(probe.stdout.toString()) as Map<String, Object?>;
    final duration = double.parse(
      (probeJson['format']! as Map<String, Object?>)['duration'].toString(),
    );
    final streams = probeJson['streams']! as List<Object?>;
    final video = streams.cast<Map<String, Object?>>().firstWhere(
          (stream) => stream['codec_type'] == 'video',
        );
    final audio = streams.cast<Map<String, Object?>>().firstWhere(
          (stream) => stream['codec_type'] == 'audio',
        );
    log.writeln(
      'probed: duration=${duration}s video=${video['codec_name']} '
      '${video['width']}x${video['height']} audio=${audio['codec_name']}',
    );
    _check((duration - 3.5).abs() < 0.15, 'probed duration ~3.5s', log);
    _check(video['width'] == 320 && video['height'] == 240, '320x240', log);

    final before = await _frameAverageRgb(mp4, 0.25, log);
    final during = await _frameAverageRgb(mp4, 1.75, log);
    final after = await _frameAverageRgb(mp4, 3.25, log);
    _check(
      before[0] > 180 && before[2] < 80,
      'before transition: red dominant',
      log,
    );
    _check(
      during[0] > 60 && during[2] > 60 && during[1] < 80,
      'mid transition: red+blue mix (purple)',
      log,
    );
    _check(
      after[2] > 180 && after[0] < 80,
      'after transition: blue dominant',
      log,
    );
    log.writeln('SMOKE: PASS');
  } catch (error) {
    failed = true;
    log.writeln('SMOKE: FAIL ($error)');
  }
  final logFile = File('${buildDir.path}/ffmpeg-smoke.log');
  await logFile.writeAsString(log.toString());
  print(log.toString());
  print('log written to ${logFile.path}');
  if (failed) exitCode = 1;
}
