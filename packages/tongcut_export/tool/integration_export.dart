/// Export-pipeline integration test with synthetic media (I3).
///
/// For each video codec (H.264/H.265/VP9/AV1) on this host:
///   1. parse `ffmpeg -encoders` exactly (no substring matching),
///   2. trial-encode 10 synthetic frames with every listed LGPL-clean
///      candidate for the platform (listed != working),
///   3. select via EncoderMatrix (trial-passed HW > SW; GPL forbidden),
///   4. if a proven encoder exists, run a REAL export through
///      FfmpegArgsBuilder (testsrc2 + sine -> preset shape), then
///      ffprobe-verify codec/dimensions/fps/audio/duration and fully
///      decode the output checking for errors.
///   5. if none exists, report NOT PROVEN for that codec — never
///      silently substitute another codec or a GPL encoder.
///
/// Exit code: 0 iff every codec that had a proven encoder exported and
/// verified, and every codec named by --require was proven. A codec
/// with no LGPL-clean encoder on this host is reported, not hidden,
/// but only fails the run when required (CI per platform decides).
///
/// Usage (from package root):
///   dart run tool/integration_export.dart [--platform linux]
///       [--ffmpeg /path/to/ffmpeg] [--ffprobe /path/to/ffprobe]
///       [--require vp9,av1] [--out DIR]
///
/// Note: the pinned TongCut build ships libraries, not an ffmpeg CLI
/// (--disable-programs); this tool drives a CLI build of the same
/// pinned source/config for CI proof. On-device proof uses the native
/// probe (native/ffmpeg/ENCODER_PROBE.md), not this tool.
library;

// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'package:tongcut_export/tongcut_export.dart';

const _codecProbeName = {
  VideoCodec.h264: 'h264',
  VideoCodec.h265: 'hevc',
  VideoCodec.vp9: 'vp9',
  VideoCodec.av1: 'av1',
};

Future<ProcessResult> _run(String exe, List<String> args,
    {Duration timeout = const Duration(seconds: 120)}) async {
  final p = await Process.start(exe, args);
  final out = p.stdout.transform(utf8.decoder).join();
  final err = p.stderr.transform(utf8.decoder).join();
  final code = await p.exitCode.timeout(timeout, onTimeout: () {
    p.kill(ProcessSignal.sigkill);
    return -9;
  });
  return ProcessResult(p.pid, code, await out, await err);
}

Future<void> main(List<String> argv) async {
  var platform = TongPlatform.linux;
  var ffmpeg = Platform.environment['FFMPEG'] ?? 'ffmpeg';
  var ffprobe = Platform.environment['FFPROBE'] ?? 'ffprobe';
  var require = <VideoCodec>{};
  var outDir = Directory('tool/integration_logs');
  for (var i = 0; i < argv.length; i++) {
    switch (argv[i]) {
      case '--platform':
        platform = TongPlatform.values.byName(argv[++i]);
      case '--ffmpeg':
        ffmpeg = argv[++i];
      case '--ffprobe':
        ffprobe = argv[++i];
      case '--require':
        require = {
          for (final n in argv[++i].split(','))
            if (n.isNotEmpty) VideoCodec.values.byName(n.trim()),
        };
      case '--out':
        outDir = Directory(argv[++i]);
      default:
        stderr.writeln('unknown arg: ${argv[i]}');
        exit(2);
    }
  }
  outDir.createSync(recursive: true);
  final log = StringBuffer();
  void say(String line) {
    print(line);
    log.writeln(line);
  }

  final version = await _run(ffmpeg, ['-hide_banner', '-version']);
  say('ffmpeg: ${(version.stdout as String).split('\n').first}');
  final buildconf = await _run(ffmpeg, ['-hide_banner', '-buildconf']);
  final confLine = (buildconf.stdout as String)
      .split('\n')
      .where((l) => l.contains('--'))
      .join(' ');
  say('buildconf: ${confLine.trim()}');

  final encRun = await _run(ffmpeg, ['-hide_banner', '-encoders']);
  final listed = parseFfmpegEncoders(encRun.stdout as String);
  say('listed encoders parsed: ${listed.length}');

  // Trial-encode every listed candidate for this platform.
  final probe = <String, ProbeStatus>{
    for (final name in listed) name: ProbeStatus.listed,
  };
  final candidates = <EncoderCandidate>[
    for (final codec in _codecProbeName.keys) ...candidatesFor(codec, platform),
  ];
  for (final c in candidates) {
    if (!listed.contains(c.ffmpegName)) {
      probe[c.ffmpegName] = ProbeStatus.absent;
      say('probe ${c.ffmpegName}: ABSENT');
      continue;
    }
    // VAAPI needs a render node + hwupload; plain lavfi frames cannot
    // feed it. Probe it the way export would (device + upload), else
    // every VAAPI encoder false-fails on pixel format, not capability.
    final isVaapi = c.ffmpegName.endsWith('_vaapi');
    final args = <String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      if (isVaapi) ...[
        '-init_hw_device',
        'vaapi=va:/dev/dri/renderD128',
        '-filter_hw_device',
        'va',
      ],
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=640x360:rate=30:duration=0.34',
      '-frames:v',
      '10',
      if (isVaapi) ...['-vf', 'format=nv12,hwupload'],
      '-c:v',
      c.ffmpegName,
      '-f',
      'null',
      '-',
    ];
    final r = await _run(ffmpeg, args, timeout: const Duration(seconds: 60));
    final ok = r.exitCode == 0;
    probe[c.ffmpegName] =
        ok ? ProbeStatus.trialPassed : ProbeStatus.trialFailed;
    final errTail = (r.stderr as String).trim().split('\n').last;
    say('probe ${c.ffmpegName}: ${ok ? 'TRIAL-PASS' : 'TRIAL-FAIL'}'
        '${ok ? '' : ' ($errTail)'}');
  }

  final matrix = EncoderMatrix(probe);
  if (matrix.forbiddenPresent.isNotEmpty) {
    say('WARNING: probed build contains GPL/nonfree encoders '
        '${matrix.forbiddenPresent} — this is NOT an LGPL-clean '
        'TongCut build; they are never selected.');
  }

  var proven = 0, notProven = 0, failed = 0;
  const builder = FfmpegArgsBuilder();
  for (final codec in _codecProbeName.keys) {
    final sel = matrix.select(codec, platform);
    say('select $sel');
    if (!sel.usable) {
      notProven++;
      say('RESULT ${codec.name}: NOT PROVEN on ${platform.name} '
          '(no LGPL-clean trial-passed encoder)');
      if (require.contains(codec)) failed++;
      continue;
    }
    final isWebm = codec == VideoCodec.vp9;
    final preset = ExportPreset(
      id: 'integration_${codec.name}',
      label: 'Integration ${codec.label}',
      tier: ResolutionTier.p720,
      fps: 30,
      videoCodec: codec,
      container: isWebm ? ExportContainer.webm : ExportContainer.mp4,
      widthOverride: 640,
      heightOverride: 360,
    );
    final outPath =
        '${outDir.path}/integration_${codec.name}.${preset.container.extension}';
    final encoder = sel.candidate!.ffmpegName;
    final isVaapi = encoder.endsWith('_vaapi');
    final args = <String>[
      '-hide_banner', '-loglevel', 'error', '-y',
      if (isVaapi) ...[
        '-init_hw_device',
        'vaapi=va:/dev/dri/renderD128',
        '-filter_hw_device',
        'va',
      ],
      '-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=30:duration=2',
      '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000:duration=2',
      // VAAPI export needs hwupload after the scale/pad chain; the
      // builder's -vf is replaced here only for that upload step.
      ...builder.encodingArgs(
        preset: preset,
        outputPath: outPath,
        videoEncoder: encoder,
      ),
    ];
    if (isVaapi) {
      final vfAt = args.indexOf('-vf');
      args[vfAt + 1] = '${args[vfAt + 1]},format=nv12,hwupload';
    }
    say('export ${codec.name} via $encoder: ${builder.shellPreview(args)}');
    final enc = await _run(ffmpeg, args, timeout: const Duration(seconds: 180));
    if (enc.exitCode != 0) {
      failed++;
      final errLines = (enc.stderr as String).trim().split('\n');
      say('RESULT ${codec.name}: FAIL encode exit=${enc.exitCode} '
          '${errLines.skip(errLines.length > 3 ? errLines.length - 3 : 0).join(' / ')}');
      continue;
    }
    final probeRun = await _run(ffprobe, [
      '-v',
      'error',
      '-show_entries',
      'stream=codec_type,codec_name,width,height,r_frame_rate,sample_rate',
      '-show_entries',
      'format=duration,size',
      '-of',
      'json',
      outPath,
    ]);
    var ok = probeRun.exitCode == 0;
    final detail = <String>[];
    if (ok) {
      final j = jsonDecode(probeRun.stdout as String) as Map<String, dynamic>;
      final streams = (j['streams'] as List).cast<Map<String, dynamic>>();
      final v = streams.firstWhere((s) => s['codec_type'] == 'video',
          orElse: () => <String, dynamic>{});
      final a = streams.firstWhere((s) => s['codec_type'] == 'audio',
          orElse: () => <String, dynamic>{});
      final dur = double.tryParse(
              '${(j['format'] as Map<String, dynamic>)['duration']}') ??
          0;
      final checks = <String, bool>{
        'video codec ${_codecProbeName[codec]}':
            v['codec_name'] == _codecProbeName[codec],
        '640x360': v['width'] == 640 && v['height'] == 360,
        'fps 30': v['r_frame_rate'] == '30/1',
        'audio ${isWebm ? 'opus' : 'aac'}':
            a['codec_name'] == (isWebm ? 'opus' : 'aac'),
        'duration ~2s': dur > 1.8 && dur < 2.3,
        'non-trivial size': File(outPath).lengthSync() > 5000,
      };
      checks.forEach((name, pass) {
        detail.add('$name=${pass ? 'PASS' : 'FAIL'}');
        ok = ok && pass;
      });
    }
    // Full decode: catches corrupt packets ffprobe alone would miss.
    final dec = await _run(ffmpeg, [
      '-v', 'error', '-i', outPath,
      // Explicit null-muxer encoders: default selection differs across
      // FFmpeg versions and can fail on a perfectly decodable file.
      '-c:v', 'wrapped_avframe', '-c:a', 'pcm_s16le', '-f', 'null', '-',
    ],
        timeout: const Duration(seconds: 60));
    // Exit code is the verdict; some FFmpeg versions print warnings
    // to stderr on a clean decode, so stderr alone must not fail it.
    final decodeOk = dec.exitCode == 0;
    final decErr = (dec.stderr as String).trim();
    detail.add('full-decode=${decodeOk ? 'PASS' : 'FAIL'}'
        '${decErr.isEmpty ? '' : ' (stderr: ${decErr.split('\n').first})'}');
    ok = ok && decodeOk;
    say('verify ${codec.name}: ${detail.join(' ')} '
        '(${File(outPath).lengthSync()} bytes)');
    if (ok) {
      proven++;
      say('RESULT ${codec.name}: PROVEN via $encoder '
          '(${sel.candidate!.accel.name})');
    } else {
      failed++;
      say('RESULT ${codec.name}: FAIL verification');
    }
  }

  say('integration tally: proven=$proven notProven=$notProven '
      'failed=$failed required=${require.map((c) => c.name).join(',')}');
  File('${outDir.path}/integration_export.log').writeAsStringSync('$log');
  exit(failed == 0 ? 0 : 1);
}
