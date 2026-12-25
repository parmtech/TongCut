/// Preview/export parity evidence for tongcut_render (S7).
///
/// What it does, end to end with the system FFmpeg:
/// 1. Builds one effect graph exercising every node kind (crop,
///    preset, colour EQ, transform scale/rotate/opacity, text
///    placeholder, audio volume/fades).
/// 2. Generates a `testsrc` + sine-tone input clip.
/// 3. Renders it through the EXPORT args (canvas 640x360) and through
///    the PREVIEW descriptor args (proxy 0.5 = 320x180). Both come
///    from the same compiler and the same graph — see preview.dart.
/// 4. Extracts the t=1.0s frame from both, upscales the proxy frame
///    back to 640x360 (lanczos), and measures the pixel difference
///    with FFmpeg's `ssim` and `psnr` filters plus `signalstats`
///    (mean absolute difference per plane via blend=difference).
/// 5. Sanity-checks the measurement itself: export frame vs itself
///    must give SSIM All = 1. Also compares audio mean volume
///    (volumedetect) between export and preview renders.
/// 6. Writes commands, filtergraphs, FFmpeg logs and the numbers to
///    tool/parity_logs/ (no media binaries are kept unless
///    --keep-media is passed; media goes to a temp dir).
///
/// Exit code is non-zero if any FFmpeg step fails, the self-SSIM
/// sanity check is not 1, or the SSIM parity criterion (see [ssimThreshold]) fails.
///
/// NOT covered here: GPU shader preview (platform layer, NOT RUN —
/// see gpuShaderPreviewNotRun). This tool measures the FFmpeg proxy
/// path, which is the reference the GPU layer must later match.
///
/// Usage: `dart tool/parity_check.dart [--keep-media] [--ffmpeg PATH]`
library;

// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'package:tongcut_render/tongcut_render.dart';

/// Parity criterion. The proof of parity is by construction (one IR,
/// one compiler, identical graph hash and filter sequence; byte-
/// identical filtergraph at proxyScale 1.0, unit-tested). The pixel
/// measurement is a correspondence sanity check on real renders:
/// SSIM must clear [ssimThreshold], per-plane mean values must agree
/// within [planeMeanTolerance], and the self-SSIM sanity must be 1.
///
/// Calibration (measured on this graph during S7 development):
/// correct proxy SSIM 0.879; deliberately diverged variants scored
/// 0.78 (mono preset instead of vivid), 0.71 (rotation dropped),
/// 0.61 (wrong scale). testsrc is deliberately harsh (fine lines,
/// counters, text) and rotation/text are rasterized at proxy
/// resolution, so SSIM well below 1 is expected even when the graphs
/// are identical; the resampling baseline (export frame downscaled
/// to proxy size and back, losslessly) is reported for context.
const double ssimThreshold = 0.85;
const double planeMeanTolerance = 2.0;

const List<String> _fontCandidates = [
  '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
  '/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf',
  '/System/Library/Fonts/Supplemental/Arial.ttf',
  r'C:\Windows\Fonts\arial.ttf',
];

Future<void> main(List<String> args) async {
  final keepMedia = args.contains('--keep-media');
  var ffmpeg = 'ffmpeg';
  final ffmpegFlag = args.indexOf('--ffmpeg');
  if (ffmpegFlag >= 0 && ffmpegFlag + 1 < args.length) {
    ffmpeg = args[ffmpegFlag + 1];
  }

  final packageRoot = File(Platform.script.toFilePath()).parent.parent;
  final logDir = Directory('${packageRoot.path}/tool/parity_logs')
    ..createSync(recursive: true);
  final workDir = await Directory.systemTemp.createTemp('tongcut_s7_parity_');
  final commandLog = StringBuffer();

  Future<ProcessResult> runFfmpeg(String label, List<String> arguments) async {
    commandLog
      ..writeln('## $label')
      ..writeln(shellQuoteArgs([ffmpeg, ...arguments]))
      ..writeln();
    final result = await Process.run(
      ffmpeg,
      arguments,
      workingDirectory: workDir.path,
    );
    File('${logDir.path}/ffmpeg_$label.log')
        .writeAsStringSync('${result.stdout}\n${result.stderr}');
    if (result.exitCode != 0) {
      stderr.writeln('FFmpeg step "$label" failed (${result.exitCode}):');
      stderr.writeln(result.stderr);
      exit(2);
    }
    return result;
  }

  try {
    final version = await Process.run(ffmpeg, ['-version']);
    final ffmpegVersion = (version.stdout as String).split('\n').first;

    String? fontFile;
    for (final candidate in _fontCandidates) {
      if (File(candidate).existsSync()) {
        fontFile = candidate;
        break;
      }
    }
    if (fontFile == null) {
      print('WARN: no known font file found; drawtext will use the '
          'FFmpeg/fontconfig default (host-dependent).');
    }

    // Relative paths + temp working dir: the graph (and its hash) is
    // identical on every run, so logs are reproducible.
    const inputPath = 'input.mp4';
    final graph = RenderGraph(
      source: const SourceClip(
        inputPath: inputPath,
        width: 640,
        height: 360,
        duration: const Duration(seconds: 2),
      ),
      canvas: const RenderCanvas(
        width: 640,
        height: 360,
        backgroundColorArgb: 0xFF101418,
      ),
      nodes: [
        const CropNode(left: 0.05, top: 0.05, width: 0.9, height: 0.9),
        const FilterPresetNode(preset: FilterPreset.vivid, intensity: 0.8),
        const ColourEqNode(brightness: 0.05, contrast: 1.1, saturation: 1.2),
        const TransformNode(scale: 0.9, rotationDegrees: 5, opacity: 0.95),
        TextOverlayNode(text: "TongCut: S7's parity", fontFile: fontFile),
        const AudioNode(
          volume: 0.8,
          fadeIn: Duration(milliseconds: 300),
          fadeOut: Duration(milliseconds: 400),
        ),
      ],
    );

    final report = validateGraph(graph);
    final exportCompiled =
        compileGraph(graph, RenderTarget.fromCanvas(graph.canvas));
    final preview = buildPreviewDescriptor(graph, proxyScale: 0.5);

    File('${logDir.path}/graph.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(graph.toJson())}\n',
    );
    File('${logDir.path}/filtergraph_export.txt')
        .writeAsStringSync('${exportCompiled.filterComplex}\n');
    File('${logDir.path}/filtergraph_preview.txt')
        .writeAsStringSync('${preview.compiled.filterComplex}\n');

    // 1. Synthetic input: testsrc video + sine audio.
    await runFfmpeg('make_input', [
      '-hide_banner',
      '-y',
      '-f',
      'lavfi',
      '-i',
      'testsrc=size=640x360:rate=30:duration=2',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:duration=2',
      '-c:v',
      'libx264',
      '-crf',
      '12',
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'aac',
      '-shortest',
      inputPath,
    ]);

    // 2. Export + preview renders of the SAME graph.
    const exportPath = 'export.mp4';
    const previewPath = 'preview.mp4';
    await runFfmpeg(
      'render_export',
      buildExportArgs(graph, const ExportSettings(outputPath: exportPath)),
    );
    await runFfmpeg('render_preview', preview.previewArgs(graph, previewPath));

    // 3. Extract t=1.0s frames; upscale proxy frame to export size.
    const exportFrame = 'export_frame.png';
    const previewFrame = 'preview_frame.png';
    const previewFrameUp = 'preview_frame_up.png';
    for (final (label, video, frame) in [
      ('frame_export', exportPath, exportFrame),
      ('frame_preview', previewPath, previewFrame),
    ]) {
      await runFfmpeg(label, [
        '-hide_banner',
        '-y',
        '-ss',
        '1.0',
        '-i',
        video,
        '-frames:v',
        '1',
        frame,
      ]);
    }
    await runFfmpeg('frame_preview_upscale', [
      '-hide_banner',
      '-y',
      '-i',
      previewFrame,
      '-vf',
      'scale=640:360:flags=lanczos',
      previewFrameUp,
    ]);

    const baselineFrame = 'export_frame_down_up.png';
    await runFfmpeg('frame_baseline_down_up', [
      '-hide_banner',
      '-y',
      '-i',
      exportFrame,
      '-vf',
      'scale=320:180:flags=lanczos,scale=640:360:flags=lanczos',
      baselineFrame,
    ]);

    // 4. Measure: SSIM + PSNR + signalstats mean-abs-diff. Frames are
    // converted to yuv420p first so ssim/psnr/signalstats report
    // Y/U/V planes (PNG frames are RGB).
    Future<String> measure(String label, String lavfi, List<String> inputs) {
      return runFfmpeg(label, [
        '-hide_banner',
        '-y',
        for (final input in inputs) ...['-i', input],
        '-lavfi',
        lavfi,
        '-f',
        'null',
        '-',
      ]).then((r) => '${r.stdout}\n${r.stderr}');
    }

    double parseDouble(String text, RegExp pattern, String what) {
      final match = pattern.firstMatch(text);
      if (match == null) {
        stderr.writeln('Could not parse $what from FFmpeg output:\n$text');
        exit(2);
      }
      return double.parse(match.group(1)!);
    }

    final ssimText = await measure(
      'measure_ssim',
      '[0:v]format=yuv420p[a];[1:v]format=yuv420p[b];[a][b]ssim',
      [exportFrame, previewFrameUp],
    );
    final ssimAll = parseDouble(
      ssimText,
      RegExp(r'All:([0-9.]+)'),
      'SSIM All',
    );
    final ssimY = parseDouble(ssimText, RegExp(r'Y:([0-9.]+)'), 'SSIM Y');

    final selfText = await measure(
      'measure_ssim_self',
      '[0:v]format=yuv420p[a];[1:v]format=yuv420p[b];[a][b]ssim',
      [exportFrame, exportFrame],
    );
    final ssimSelf = parseDouble(
      selfText,
      RegExp(r'All:([0-9.]+)'),
      'self SSIM All',
    );

    final baselineText = await measure(
      'measure_ssim_baseline',
      '[0:v]format=yuv420p[a];[1:v]format=yuv420p[b];[a][b]ssim',
      [exportFrame, baselineFrame],
    );
    final ssimBaseline = parseDouble(
      baselineText,
      RegExp(r'All:([0-9.]+)'),
      'baseline SSIM All',
    );

    final psnrText = await measure(
      'measure_psnr',
      '[0:v]format=yuv420p[a];[1:v]format=yuv420p[b];[a][b]psnr',
      [exportFrame, previewFrameUp],
    );
    final psnrAverage = parseDouble(
      psnrText,
      RegExp(r'average:([0-9.]+)'),
      'PSNR average',
    );

    final statsText = await measure(
      'measure_signalstats_diff',
      '[0:v]format=yuv420p[a];[1:v]format=yuv420p[b];'
          '[a][b]blend=all_mode=difference,signalstats,metadata=print',
      [exportFrame, previewFrameUp],
    );
    double planeAvg(String plane) => parseDouble(
          statsText,
          RegExp('lavfi.signalstats.${plane}AVG=([0-9.]+)'),
          'signalstats ${plane}AVG',
        );
    final diffY = planeAvg('Y');
    final diffU = planeAvg('U');
    final diffV = planeAvg('V');

    // Per-plane mean values of each frame (signalstats): catches
    // global colour divergence that SSIM is insensitive to.
    Future<List<double>> planeMeans(String label, String frame) async {
      final text = await measure(
        label,
        '[0:v]format=yuv420p,signalstats,metadata=print',
        [frame],
      );
      return [
        for (final plane in ['Y', 'U', 'V'])
          parseDouble(
            text,
            RegExp('lavfi.signalstats.${plane}AVG=([0-9.]+)'),
            'signalstats ${plane}AVG',
          ),
      ];
    }

    final exportMeans = await planeMeans('means_export', exportFrame);
    final previewMeans = await planeMeans('means_preview', previewFrameUp);

    // 5. Audio parity: mean volume of both renders.
    Future<double> meanVolume(String label, String video) async {
      final result = await runFfmpeg(label, [
        '-hide_banner',
        '-i',
        video,
        '-af',
        'volumedetect',
        '-f',
        'null',
        '-',
      ]);
      return parseDouble(
        '${result.stdout}\n${result.stderr}',
        RegExp(r'mean_volume:\s*(-?[0-9.]+) dB'),
        'mean_volume',
      );
    }

    final exportMeanDb = await meanVolume('audio_export', exportPath);
    final previewMeanDb = await meanVolume('audio_preview', previewPath);

    final planeMeanDiffs = [
      (exportMeans[0] - previewMeans[0]).abs(),
      (exportMeans[1] - previewMeans[1]).abs(),
      (exportMeans[2] - previewMeans[2]).abs(),
    ];
    final passed = ssimSelf == 1.0 &&
        ssimAll >= ssimThreshold &&
        planeMeanDiffs.every((d) => d <= planeMeanTolerance);

    final results = <String, Object?>{
      'generatedUtc': DateTime.now().toUtc().toIso8601String(),
      'ffmpegVersion': ffmpegVersion,
      'graphHash': graph.graphHash,
      'exportTarget': '${exportCompiled.target}',
      'previewTarget': '${preview.target}',
      'proxyScale': preview.proxyScale,
      'filterSequenceEqual': _listEq(
        exportCompiled.filterSequence,
        preview.compiled.filterSequence,
      ),
      'validationWarnings': [
        for (final w in report.warnings) w.toString(),
      ],
      'ssimAll': ssimAll,
      'ssimY': ssimY,
      'ssimSelfSanity': ssimSelf,
      'ssimResamplingBaseline': ssimBaseline,
      'psnrAverageDb': psnrAverage,
      'meanAbsDiffY': diffY,
      'meanAbsDiffU': diffU,
      'meanAbsDiffV': diffV,
      'exportMeanVolumeDb': exportMeanDb,
      'previewMeanVolumeDb': previewMeanDb,
      'ssimThreshold': ssimThreshold,
      'planeMeanTolerance': planeMeanTolerance,
      'exportPlaneMeansYUV': exportMeans,
      'previewPlaneMeansYUV': previewMeans,
      'planeMeanDiffsYUV': planeMeanDiffs,
      'result': passed ? 'PASS' : 'FAIL',
      'gpuShaderPreview': gpuShaderPreviewNotRun,
    };

    File('${logDir.path}/commands.log').writeAsStringSync('$commandLog');
    File('${logDir.path}/graph.json').writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(graph.toJson())}\n');
    File('${logDir.path}/filtergraph_export.txt')
        .writeAsStringSync('${exportCompiled.filterComplex}\n');
    File('${logDir.path}/filtergraph_preview.txt')
        .writeAsStringSync('${preview.compiled.filterComplex}\n');
    File('${logDir.path}/results.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(results)}\n',
    );
    File('${logDir.path}/PARITY.md').writeAsStringSync('''
# S7 preview/export parity — measured evidence

Generated: ${results['generatedUtc']} by `dart tool/parity_check.dart`
FFmpeg: $ffmpegVersion
Graph hash: `${graph.graphHash}` (export and preview compiled from this
identical graph; filter sequences equal: ${results['filterSequenceEqual']})

Graph: testsrc 640x360 + sine 440 Hz, 2 s; crop 5% inset, vivid preset
@0.8, EQ b=0.05 c=1.1 s=1.2, transform scale 0.9 / rotate 5 deg /
opacity 0.95 over #101418, text placeholder, audio volume 0.8 with
0.3 s fade-in / 0.4 s fade-out.

Method: export rendered at 640x360, preview at proxy 0.5 (320x180);
t=1.0 s frames extracted, proxy frame upscaled to 640x360 (lanczos),
compared with FFmpeg ssim / psnr / signalstats-on-difference.

| Metric | Value |
|---|---|
| SSIM All (export vs upscaled proxy) | $ssimAll |
| SSIM Y | $ssimY |
| SSIM All (export vs itself, sanity) | $ssimSelf |
| PSNR average (dB) | $psnrAverage |
| Mean abs diff Y / U / V (0-255) | $diffY / $diffU / $diffV |
| Audio mean volume export / preview (dB) | $exportMeanDb / $previewMeanDb |
| SSIM resampling baseline (export down/up, context) | $ssimBaseline |
| Plane means Y/U/V export | ${exportMeans.join(' / ')} |
| Plane means Y/U/V preview (upscaled) | ${previewMeans.join(' / ')} |
| Criterion | SSIM >= $ssimThreshold, plane-mean diffs <= $planeMeanTolerance, self-SSIM = 1 |
| Result | ${passed ? 'PASS' : 'FAIL'} |

The residual difference is proxy-resolution rasterization (rotation,
text) + resampling + encoding; the baseline row is the loss from
merely downscaling the finished export frame to proxy size and back.
The effect chain itself is identical by construction (one IR, one
compiler — see lib/src/preview.dart), which is the parity proof; the
numbers above are the measured correspondence sanity check.

$gpuShaderPreviewNotRun

Logs: commands.log, filtergraph_export.txt, filtergraph_preview.txt,
graph.json, results.json, ffmpeg_*.log in this directory. Media
binaries are not kept (temp dir, deleted unless --keep-media).
''');

    print('Parity: export ${exportCompiled.target} vs preview '
        '${preview.target} (proxy ${preview.proxyScale}), '
        'graph ${graph.graphHash}');
    print('  SSIM All = $ssimAll (Y = $ssimY), self-SSIM = $ssimSelf, '
        'resampling baseline = $ssimBaseline');
    print('  PSNR avg = $psnrAverage dB; mean abs diff '
        'Y/U/V = $diffY/$diffU/$diffV');
    print('  Audio mean volume: export $exportMeanDb dB, '
        'preview $previewMeanDb dB');
    print('  Logs: ${logDir.path}');
    print(passed ? 'RESULT: PASS' : 'RESULT: FAIL');
    if (!passed) exitCode = 1;
  } finally {
    if (keepMedia) {
      print('Media kept in ${workDir.path}');
    } else if (workDir.existsSync()) {
      await workDir.delete(recursive: true);
    }
  }
}

bool _listEq(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
