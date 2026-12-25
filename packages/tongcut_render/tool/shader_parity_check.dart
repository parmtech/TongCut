/// I2 shader parity measurement: CPU reference (identical math to
/// the GPU fragment shader) vs the FFmpeg export filtergraph, same
/// graph, same source frame, same output size.
///
/// This measures how close the shader colour/geometry math lands to
/// export on real FFmpeg renders. It does NOT prove on-device GPU
/// execution (NOT RUN — no device in this environment); it proves
/// the math the shader runs, against the export compiler's output.
///
/// Usage: `dart tool/shader_parity_check.dart` (needs system ffmpeg).
/// Writes logs + results.json to tool/shader_parity_logs/ and exits
/// non-zero if mean absolute difference exceeds the stated budget.
library;

// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:tongcut_render/tongcut_render.dart';

/// Mean-abs-diff budget (0..255 scale) for the full graph. Residual
/// sources, all measured rather than hidden: FFmpeg LUT rounding
/// (brightness is not perfectly linear), lanczos vs bilinear
/// resampling under rotation/scale, YUV420 chroma subsampling in
/// export vs RGB texture in preview. A deliberately wrong graph
/// (wrong preset) scores far above this; see results.json control.
const double meanAbsDiffBudget = 12.0;

Future<Uint8List> _ffmpegFrame(
  List<String> args,
  String logName,
  Directory logDir,
) async {
  final result = await Process.run('ffmpeg', args, stdoutEncoding: null);
  await File('${logDir.path}/$logName').writeAsString(
    'ffmpeg ${args.join(' ')}\n'
    'exit=${result.exitCode}\n'
    '${result.stderr is List<int> ? utf8.decode(result.stderr as List<int>, allowMalformed: true) : result.stderr}',
  );
  if (result.exitCode != 0) {
    throw StateError('ffmpeg failed ($logName): exit ${result.exitCode}');
  }
  return Uint8List.fromList(result.stdout as List<int>);
}

({double meanAbs, double maxAbs, double psnrDb}) _compare(
  Uint8List a,
  Uint8List b,
) {
  var sumAbs = 0.0;
  var sumSq = 0.0;
  var maxAbs = 0.0;
  var count = 0;
  for (var i = 0; i < a.length; i += 4) {
    for (var c = 0; c < 3; c++) {
      final diff = (a[i + c] - b[i + c]).abs().toDouble();
      sumAbs += diff;
      sumSq += diff * diff;
      if (diff > maxAbs) maxAbs = diff;
      count++;
    }
  }
  final mse = sumSq / count;
  final psnr =
      mse == 0 ? double.infinity : 10 * math.log(255 * 255 / mse) / math.ln10;
  return (meanAbs: sumAbs / count, maxAbs: maxAbs, psnrDb: psnr);
}

Future<void> main() async {
  final logDir = Directory('tool/shader_parity_logs');
  await logDir.create(recursive: true);
  const width = 320;
  const height = 240;

  // Source frame: testsrc2 (colourful, detailed) as RGBA for the CPU
  // reference, and the same lavfi source fed to the export graph.
  final sourceBytes = await _ffmpegFrame(
    [
      '-hide_banner',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=s=${width}x$height:r=25:d=0.04',
      '-frames:v',
      '1',
      '-f',
      'rawvideo',
      '-pix_fmt',
      'rgba',
      '-',
    ],
    'ffmpeg_source_frame.log',
    logDir,
  );
  final source = RgbaImage(width, height, sourceBytes);

  RenderGraph graphFor(FilterPreset preset) => RenderGraph(
        source: const SourceClip(
          inputPath: 'testsrc2',
          width: width,
          height: height,
          duration: Duration(milliseconds: 40),
          hasAudio: false,
        ),
        canvas: const RenderCanvas(width: width, height: height),
        nodes: [
          const CropNode(left: 0.05, top: 0.05, width: 0.9, height: 0.9),
          FilterPresetNode(preset: preset, intensity: 0.8),
          const ColourEqNode(brightness: 0.03, contrast: 1.1, saturation: 1.15),
          const TransformNode(scale: 0.9, rotationDegrees: 5, opacity: 0.95),
          const ColourEqNode(brightness: -0.02),
        ],
      );

  final graph = graphFor(FilterPreset.warm);
  final compiled = compileGraph(graph, const RenderTarget(width, height));
  await File('${logDir.path}/filtergraph_export.txt')
      .writeAsString('${compiled.filterComplex}\n');
  await File('${logDir.path}/graph.json')
      .writeAsString('${jsonEncode(graph.toJson())}\n');

  // Export frame: lavfi source through the export filtergraph. The
  // graph's trim/setpts operate on the lavfi input the same way they
  // would on a file input.
  final exportBytes = await _ffmpegFrame(
    [
      '-hide_banner',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=s=${width}x$height:r=25:d=0.04',
      '-filter_complex',
      compiled.filterComplex,
      '-map',
      compiled.videoLabel,
      '-frames:v',
      '1',
      '-f',
      'rawvideo',
      '-pix_fmt',
      'rgba',
      '-',
    ],
    'ffmpeg_export_frame.log',
    logDir,
  );

  final program = buildGpuPreviewProgram(graph);
  if (!program.supported) {
    throw StateError('graph unexpectedly unsupported: '
        '${program.unsupportedReasons}');
  }
  final cpuFrame = renderCpuReference(
    program,
    source,
    targetWidth: width,
    targetHeight: height,
  );
  final parity = _compare(cpuFrame.pixels, exportBytes);

  // Control: same pipeline, wrong preset (mono). Must score much
  // worse, proving the measurement can actually detect divergence.
  final controlProgram = buildGpuPreviewProgram(graphFor(FilterPreset.mono));
  final controlFrame = renderCpuReference(
    controlProgram,
    source,
    targetWidth: width,
    targetHeight: height,
  );
  final control = _compare(controlFrame.pixels, exportBytes);

  // Colour-only check (no geometry): colour-stage math in isolation.
  final colourGraph = RenderGraph(
    source: graph.source,
    canvas: graph.canvas,
    nodes: const [
      FilterPresetNode(preset: FilterPreset.warm, intensity: 0.8),
      ColourEqNode(brightness: 0.03, contrast: 1.1, saturation: 1.15),
    ],
  );
  final colourCompiled =
      compileGraph(colourGraph, const RenderTarget(width, height));
  final colourExport = await _ffmpegFrame(
    [
      '-hide_banner',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=s=${width}x$height:r=25:d=0.04',
      '-filter_complex',
      colourCompiled.filterComplex,
      '-map',
      colourCompiled.videoLabel,
      '-frames:v',
      '1',
      '-f',
      'rawvideo',
      '-pix_fmt',
      'rgba',
      '-',
    ],
    'ffmpeg_colour_export_frame.log',
    logDir,
  );
  final colourCpu = renderCpuReference(
    buildGpuPreviewProgram(colourGraph),
    source,
    targetWidth: width,
    targetHeight: height,
  );
  final colourParity = _compare(colourCpu.pixels, colourExport);

  final results = {
    'graphHash': graph.graphHash,
    'size': '${width}x$height',
    'fullGraph': {
      'meanAbsDiff': parity.meanAbs,
      'maxAbsDiff': parity.maxAbs,
      'psnrDb': parity.psnrDb,
      'budgetMeanAbsDiff': meanAbsDiffBudget,
      'withinBudget': parity.meanAbs <= meanAbsDiffBudget,
    },
    'colourOnly': {
      'meanAbsDiff': colourParity.meanAbs,
      'maxAbsDiff': colourParity.maxAbs,
      'psnrDb': colourParity.psnrDb,
    },
    'controlWrongPresetMono': {
      'meanAbsDiff': control.meanAbs,
      'maxAbsDiff': control.maxAbs,
      'psnrDb': control.psnrDb,
    },
    'notRun': 'real GPU/device shader execution; this measures the shader '
        'math via the CPU reference against FFmpeg export',
  };
  await File('${logDir.path}/results.json').writeAsString(
      '${const JsonEncoder.withIndent('  ').convert(results)}\n');
  await File('${logDir.path}/SHADER_PARITY.md').writeAsString('''
# Shader preview parity (I2)

CPU reference (identical math to the GPU fragment shader) vs FFmpeg
export filtergraph, same graph (`${graph.graphHash}`), testsrc2
${width}x$height, one frame.

- Full graph (crop + warm preset 0.8 + EQ + transform
  scale/rotate/opacity + post EQ): mean abs diff
  ${parity.meanAbs.toStringAsFixed(3)}/255, max ${parity.maxAbs},
  PSNR ${parity.psnrDb.toStringAsFixed(2)} dB. Budget
  $meanAbsDiffBudget mean abs diff.
- Colour only (preset + EQ, no geometry): mean abs diff
  ${colourParity.meanAbs.toStringAsFixed(3)}/255, PSNR
  ${colourParity.psnrDb.toStringAsFixed(2)} dB.
- Control (wrong preset, mono): mean abs diff
  ${control.meanAbs.toStringAsFixed(3)}/255 — the measurement
  detects divergence.

Residuals: FFmpeg LUT rounding, lanczos (export) vs bilinear
(preview) resampling under rotation, YUV420 chroma subsampling in
export vs RGB texture in preview.

NOT RUN: real GPU/device execution of the shader. This proves the
math, not a device frame.
''');
  print('full graph meanAbs=${parity.meanAbs.toStringAsFixed(3)} '
      'psnr=${parity.psnrDb.toStringAsFixed(2)}dB '
      'budget=$meanAbsDiffBudget');
  print('colour only meanAbs=${colourParity.meanAbs.toStringAsFixed(3)} '
      'psnr=${colourParity.psnrDb.toStringAsFixed(2)}dB');
  print('control mono meanAbs=${control.meanAbs.toStringAsFixed(3)}');
  if (parity.meanAbs > meanAbsDiffBudget) {
    print('RESULT: FAIL (over budget)');
    exit(1);
  }
  if (control.meanAbs <= parity.meanAbs * 2) {
    print('RESULT: FAIL (control did not diverge)');
    exit(1);
  }
  print('RESULT: PASS');
}
