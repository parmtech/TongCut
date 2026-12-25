/// Synthetic 4K proxy performance proof (K4).
///
/// Generates a synthetic 3840x2160 clip with FFmpeg lavfi (no sample
/// media, nothing downloaded), then, using this package's own logic:
///   1. plans a mid-class proxy (960x540) and generates it with the
///      exact [proxyFfmpegArgs] the app would run;
///   2. extracts a preview frame from the PROXY (preview path);
///   3. exports full-res 3840x2160 from the ORIGINAL with a starter
///      filter preset applied (export path), guarded by
///      [SourceSelector.assertExportIsNotProxy];
///   4. probes every output with ffprobe and asserts dimensions and
///      duration, and checks the proxy against [ProxyPerfBudget].
///
/// Prints a JSON report with measured times/sizes and exits non-zero
/// on any failed assertion. Timings are host measurements, not
/// device claims.
///
/// Usage: dart tool/proxy_perf.dart [--seconds=1] [--fps=24]
///        [--out=<dir>] [--ffmpeg=ffmpeg] [--ffprobe=ffprobe]
library;

// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'package:tongcut_assets/tongcut_assets.dart';

Future<({int exitCode, String stdout, String stderr, double elapsedMs})> _run(
    String exe, List<String> args) async {
  final watch = Stopwatch()..start();
  final result = await Process.run(exe, args);
  watch.stop();
  return (
    exitCode: result.exitCode,
    stdout: result.stdout as String,
    stderr: result.stderr as String,
    elapsedMs: watch.elapsedMicroseconds / 1000,
  );
}

Future<Map<String, Object?>> _probe(String ffprobe, String path) async {
  final result = await _run(ffprobe, [
    '-v',
    'error',
    '-show_entries',
    'stream=codec_type,width,height,avg_frame_rate',
    '-show_entries',
    'format=duration,size',
    '-of',
    'json',
    path,
  ]);
  if (result.exitCode != 0) {
    throw StateError('ffprobe failed for $path: ${result.stderr}');
  }
  final decoded = jsonDecode(result.stdout) as Map<String, Object?>;
  final streams = decoded['streams'] as List<Object?>;
  final video = streams
      .cast<Map<String, Object?>>()
      .firstWhere((s) => s['codec_type'] == 'video');
  final format = decoded['format'] as Map<String, Object?>;
  final rate = (video['avg_frame_rate'] as String).split('/');
  final fps = rate.length == 2 && double.parse(rate[1]) != 0
      ? double.parse(rate[0]) / double.parse(rate[1])
      : 0.0;
  return {
    'width': video['width'],
    'height': video['height'],
    'fps': double.parse(fps.toStringAsFixed(3)),
    // Still images (preview frame) have no duration.
    'durationSeconds': format['duration'] is String
        ? double.parse(
            double.parse(format['duration'] as String).toStringAsFixed(3))
        : 0.0,
    'bytes': format['size'] is String
        ? int.parse(format['size'] as String)
        : File(path).lengthSync(),
  };
}

void _check(bool condition, String label, List<String> failures) {
  print('${condition ? 'PASS' : 'FAIL'}  $label');
  if (!condition) failures.add(label);
}

Future<void> main(List<String> argv) async {
  var seconds = 1.0;
  var fps = 24;
  var ffmpeg = 'ffmpeg';
  var ffprobe = 'ffprobe';
  Directory? outDir;
  for (final arg in argv) {
    if (arg.startsWith('--seconds=')) {
      seconds = double.parse(arg.substring(10));
    } else if (arg.startsWith('--fps=')) {
      fps = int.parse(arg.substring(6));
    } else if (arg.startsWith('--ffmpeg=')) {
      ffmpeg = arg.substring(9);
    } else if (arg.startsWith('--ffprobe=')) {
      ffprobe = arg.substring(10);
    } else if (arg.startsWith('--out=')) {
      outDir = Directory(arg.substring(6));
    } else {
      stderr.writeln('Unknown argument: $arg');
      exit(2);
    }
  }
  final dir = outDir ?? await Directory.systemTemp.createTemp('tc_k4_');
  await dir.create(recursive: true);
  final failures = <String>[];
  final samples = <PerfSample>[];
  final frames = (seconds * fps).round();

  // 1. Synthetic 4K source (lavfi testsrc2 + sine; generated here).
  final original = '${dir.path}/original-4k.mp4';
  var result = await _run(ffmpeg, [
    '-y',
    '-f',
    'lavfi',
    '-i',
    'testsrc2=size=3840x2160:rate=$fps:duration=$seconds',
    '-f',
    'lavfi',
    '-i',
    'sine=frequency=440:sample_rate=44100:duration=$seconds',
    '-c:v',
    'mpeg4',
    '-q:v',
    '5',
    '-pix_fmt',
    'yuv420p',
    '-c:a',
    'aac',
    '-shortest',
    original,
  ]);
  if (result.exitCode != 0) {
    stderr.writeln('synthetic 4K generation failed:\n${result.stderr}');
    exit(1);
  }
  samples.add(PerfSample(
    name: 'synthetic-4k-generate',
    elapsedMs: result.elapsedMs,
    frames: frames,
    bytes: File(original).lengthSync(),
  ));
  final originalProbe = await _probe(ffprobe, original);
  _check(
      originalProbe['width'] == 3840 && originalProbe['height'] == 2160,
      'original is 3840x2160 (got ${originalProbe['width']}x'
      '${originalProbe['height']})',
      failures);

  final source = SourceMedia(
    id: 'synthetic-4k',
    uri: original,
    width: 3840,
    height: 2160,
    fps: fps.toDouble(),
    durationSeconds: seconds,
    fingerprint: 'sha256:${sha256Hex(File(original).readAsBytesSync())}',
  );

  // 2. Generate proxy with the package's policy + args (mid class).
  final decision = ProxyPolicy.forDevice(DeviceClass.mid).decide(source);
  _check(
      decision.needsProxy,
      'policy requires proxy for 4K: '
      '${decision.reasons.join('; ')}',
      failures);
  final plan = decision.plan!;
  final proxyPath = '${dir.path}/proxy.mp4';
  result = await _run(
    ffmpeg,
    proxyFfmpegArgs(source: source, plan: plan, proxyUri: proxyPath),
  );
  if (result.exitCode != 0) {
    stderr.writeln('proxy generation failed:\n${result.stderr}');
    exit(1);
  }
  samples.add(PerfSample(
    name: 'proxy-generate',
    elapsedMs: result.elapsedMs,
    frames: frames,
    bytes: File(proxyPath).lengthSync(),
  ));
  final proxyProbe = await _probe(ffprobe, proxyPath);
  _check(
      proxyProbe['width'] == 960 && proxyProbe['height'] == 540,
      'proxy is 960x540 (got ${proxyProbe['width']}x'
      '${proxyProbe['height']})',
      failures);
  final record = ProxyRecord(
    sourceId: source.id,
    sourceFingerprint: source.fingerprint,
    proxyUri: proxyPath,
    status: ProxyStatus.ready,
    width: proxyProbe['width'] as int,
    height: proxyProbe['height'] as int,
    fps: proxyProbe['fps'] as double,
    durationSeconds: proxyProbe['durationSeconds'] as double,
  );
  final recordProblems = record.validateAgainst(source);
  _check(recordProblems.isEmpty,
      'proxy record validates against source $recordProblems', failures);
  final budgetProblems = const ProxyPerfBudget().check(
    sourceWidth: 3840,
    sourceHeight: 2160,
    proxyWidth: record.width,
    proxyHeight: record.height,
    proxyFps: record.fps,
  );
  _check(
      budgetProblems.isEmpty,
      'proxy within perf budget '
      '(pixel ratio ${plan.pixelRatio(source).toStringAsFixed(4)}) '
      '$budgetProblems',
      failures);

  // 3. Preview frame comes from the proxy.
  final preview = SourceSelector.preview(source, proxy: record);
  _check(preview.usingProxy && preview.uri == proxyPath,
      'preview selects proxy', failures);
  final previewFrame = '${dir.path}/preview-frame.png';
  result = await _run(ffmpeg, [
    '-y',
    '-i',
    preview.uri,
    '-frames:v',
    '1',
    previewFrame,
  ]);
  if (result.exitCode != 0) {
    stderr.writeln('preview frame failed:\n${result.stderr}');
    exit(1);
  }
  samples.add(PerfSample(
    name: 'preview-frame-from-proxy',
    elapsedMs: result.elapsedMs,
    frames: 1,
    bytes: File(previewFrame).lengthSync(),
  ));
  final previewProbe = await _probe(ffprobe, previewFrame);
  _check(previewProbe['width'] == 960 && previewProbe['height'] == 540,
      'preview frame is proxy-sized 960x540', failures);

  // 4. Export full-res from the ORIGINAL with a starter grade.
  final exportUri = SourceSelector.export(source, proxy: record);
  SourceSelector.assertExportIsNotProxy(exportUri, proxy: record);
  _check(exportUri == original, 'export selects original full-res', failures);
  final grade = FilterPreset(
    id: 'matte-lemon',
    name: 'Matte Lemon',
    redShift: 0.06,
    greenShift: 0.04,
    blueShift: -0.10,
    hueDegrees: -4,
    saturation: 1.08,
    gamma: 1.02,
  );
  final exportPath = '${dir.path}/export-fullres.mp4';
  result = await _run(ffmpeg, [
    '-y',
    '-i',
    exportUri,
    '-vf',
    grade.ffmpegFilter(),
    '-c:v',
    'mpeg4',
    '-q:v',
    '5',
    '-pix_fmt',
    'yuv420p',
    '-c:a',
    'aac',
    exportPath,
  ]);
  if (result.exitCode != 0) {
    stderr.writeln('full-res export failed:\n${result.stderr}');
    exit(1);
  }
  samples.add(PerfSample(
    name: 'export-fullres-4k',
    elapsedMs: result.elapsedMs,
    frames: frames,
    bytes: File(exportPath).lengthSync(),
  ));
  final exportProbe = await _probe(ffprobe, exportPath);
  _check(
      exportProbe['width'] == 3840 && exportProbe['height'] == 2160,
      'export is full-res 3840x2160 (got ${exportProbe['width']}x'
      '${exportProbe['height']})',
      failures);
  _check(
      ((exportProbe['durationSeconds'] as double) - seconds).abs() < 0.25,
      'export duration ~${seconds}s '
      '(got ${exportProbe['durationSeconds']}s)',
      failures);

  final report = {
    'synthetic': 'ffmpeg lavfi testsrc2 3840x2160 @ $fps fps, '
        '${seconds}s, sine audio; mpeg4 (LGPL native encoder)',
    'original': originalProbe,
    'proxy': {...proxyProbe, 'pixelRatio': plan.pixelRatio(source)},
    'previewFrame': previewProbe,
    'export': exportProbe,
    'samples': [
      for (final sample in samples)
        {
          ...sample.toJson(),
          'realtimeFactor':
              double.parse(sample.realtimeFactor(seconds).toStringAsFixed(2)),
        },
    ],
    'failures': failures,
  };
  print(const JsonEncoder.withIndent('  ').convert(report));
  print(failures.isEmpty
      ? 'RESULT: PASS (${samples.length} measured operations)'
      : 'RESULT: FAIL ${failures.length} checks');
  exit(failures.isEmpty ? 0 : 1);
}
