/// Shader-preview parity measurement (parity slice): CPU reference
/// (identical math to the GPU fragment shader) vs FFmpeg export
/// filters, same synthetic frame, same size, for every effect the
/// shader now carries — blur, mask shapes, chroma key (no
/// despill), range blur/preset, grade vignette + sharpen — plus
/// the two that stay on the labelled FFmpeg graph-still fallback
/// (chroma despill, grade grain) measured to justify the routing.
///
/// Stated tolerance for shader-carried effects: mean abs diff
/// <= 4.0/255 on the synthetic 320x240 frame below (gradient +
/// shapes + disc, fed as raw RGB to both paths so the measurement
/// isolates the effect math from YUV420 chroma subsampling in
/// the export pipeline; on testsrc2 through the full export
/// graph the same models measured blur sigma6 mean 10.8/255 and
/// vignette50 mean 3.4/255, dominated by subsampled saturated
/// text edges — recorded in docs/PREVIEW_PARITY.md). Max diff is
/// reported, not budgeted (single edge pixels dominate it).
///
/// This does NOT prove on-device GPU execution (NOT RUN); it
/// proves the math the shader runs against FFmpeg export.
///
/// Usage: `dart tool/preview_parity_check.dart` (needs ffmpeg).
/// Writes tool/preview_parity_logs/results.json + summary.md and
/// exits non-zero if a shader-carried case exceeds tolerance.
library;

// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_render/tongcut_render.dart';

const int width = 320;
const int height = 240;
const double toleranceMeanAbs = 4.0;

Future<Uint8List> _ffmpeg(List<String> args) async {
  final result = await Process.run('ffmpeg', args, stdoutEncoding: null);
  if (result.exitCode != 0) {
    throw StateError(
      'ffmpeg failed: ${args.join(' ')}\n'
      '${utf8.decode(result.stderr as List<int>, allowMalformed: true)}',
    );
  }
  return Uint8List.fromList(result.stdout as List<int>);
}

({double meanAbs, double maxAbs}) _compare(Uint8List a, Uint8List b) {
  var sum = 0.0;
  var maxAbs = 0.0;
  var count = 0;
  for (var i = 0; i < a.length; i += 4) {
    for (var c = 0; c < 3; c++) {
      final d = (a[i + c] - b[i + c]).abs().toDouble();
      sum += d;
      maxAbs = math.max(maxAbs, d);
      count++;
    }
  }
  return (meanAbs: sum / count, maxAbs: maxAbs);
}

RenderGraph _graph(List<EffectNode> nodes) => RenderGraph(
      source: const SourceClip(
        inputPath: 'testsrc2',
        width: width,
        height: height,
        duration: Duration(milliseconds: 40),
        hasAudio: false,
      ),
      canvas: const RenderCanvas(
        width: width,
        height: height,
        backgroundColorArgb: 0xFF0000FF,
      ),
      nodes: nodes,
    );

Future<void> main() async {
  final logDir = Directory('tool/preview_parity_logs');
  await logDir.create(recursive: true);
  final results = <String, Object?>{};
  var failures = 0;

  Future<void> record(
    String name,
    Uint8List cpuPixels,
    Uint8List exportPixels, {
    required bool shaderCarried,
  }) async {
    final diff = _compare(cpuPixels, exportPixels);
    final within = diff.meanAbs <= toleranceMeanAbs;
    if (shaderCarried && !within) failures++;
    results[name] = {
      'meanAbsDiff': double.parse(diff.meanAbs.toStringAsFixed(3)),
      'maxAbsDiff': diff.maxAbs,
      'shaderCarried': shaderCarried,
      'withinTolerance': within,
    };
    print(
      '$name: mean ${diff.meanAbs.toStringAsFixed(3)}/255 '
      'max ${diff.maxAbs} ${shaderCarried ? (within ? 'OK' : 'OVER TOLERANCE') : '(fallback, measured)'}',
    );
  }

  // Source frame: synthetic gradient + shapes + disc, generated
  // here and fed as raw RGBA to FFmpeg so both paths start from
  // identical pixels.
  final sourceBytes = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      var rgb = [
        40 + (180 * x / width).round(),
        60 + (140 * y / height).round(),
        200 - (120 * x / width).round(),
      ];
      if (x >= 40 && x < 140 && y >= 40 && y < 120) rgb = [210, 80, 60];
      if (x >= 180 && x < 300 && y >= 120 && y < 210) rgb = [60, 180, 90];
      final dx = x - 90;
      final dy = y - 170;
      if (dx * dx + dy * dy < 45 * 45) rgb = [240, 220, 120];
      sourceBytes[i] = rgb[0];
      sourceBytes[i + 1] = rgb[1];
      sourceBytes[i + 2] = rgb[2];
      sourceBytes[i + 3] = 255;
    }
  }
  final sourceFile = File('${logDir.path}/synthetic_source.rgba');
  await sourceFile.writeAsBytes(sourceBytes);
  final source = RgbaImage(width, height, sourceBytes);
  List<String> rawInput() => [
        '-f',
        'rawvideo',
        '-pix_fmt',
        'rgba',
        '-s',
        '${width}x$height',
        '-i',
        sourceFile.path,
      ];

  Future<Uint8List> exportGraph(RenderGraph graph) {
    final compiled = compileGraph(graph, const RenderTarget(width, height));
    return _ffmpeg([
      '-hide_banner',
      '-v',
      'error',
      ...rawInput(),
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
    ]);
  }

  Uint8List cpuGraph(
    RenderGraph graph, {
    ShaderPreviewEffects effects = const ShaderPreviewEffects(),
  }) =>
      renderCpuReference(
        buildGpuPreviewProgram(graph, effects: effects),
        source,
        targetWidth: width,
        targetHeight: height,
      ).pixels;

  // Per-clip blur (export gblur at source size).
  for (final sigma in [2.0, 6.0]) {
    final graph = _graph([BlurNode(sigma: sigma)]);
    await record(
      'blurSigma${sigma.toInt()}',
      cpuGraph(graph),
      await exportGraph(graph),
      shaderCarried: true,
    );
  }

  // Mask shapes (export geq alpha over blue background).
  final masks = <String, colour.Mask>{
    'maskCircle': colour.CircleMask(
      radiusX: 0.35,
      radiusY: 0.35,
      feather: 0.05,
    ),
    'maskRect': colour.RectMask(
      width: 0.7,
      height: 0.7,
      cornerRadius: 0.05,
      feather: 0.05,
    ),
    'maskLinear': colour.LinearMask(angleDegrees: 30, feather: 0.1),
  };
  for (final entry in masks.entries) {
    final exportBytes = await _ffmpeg([
      '-hide_banner',
      '-v',
      'error',
      ...rawInput(),
      '-filter_complex',
      '[0:v]${entry.value.toFfmpegGeqFilter()}[fg];'
          'color=c=blue:s=${width}x$height[bg];'
          '[bg][fg]overlay=0:0,format=rgba[vout]',
      '-map',
      '[vout]',
      '-frames:v',
      '1',
      '-f',
      'rawvideo',
      '-pix_fmt',
      'rgba',
      '-',
    ]);
    await record(
      entry.key,
      cpuGraph(
        _graph(const []),
        effects: ShaderPreviewEffects(mask: entry.value),
      ),
      exportBytes,
      shaderCarried: true,
    );
  }

  // Chroma key on a synthetic green-screen frame (green bg, red
  // subject, greenish mixed block), composited over blue.
  final chromaPixels = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      var rgb = [0, 255, 0];
      if (x >= 80 && x < 240 && y >= 60 && y < 180) rgb = [200, 100, 50];
      if (x >= 110 && x < 170 && y >= 90 && y < 150) rgb = [100, 200, 100];
      chromaPixels[i] = rgb[0];
      chromaPixels[i + 1] = rgb[1];
      chromaPixels[i + 2] = rgb[2];
      chromaPixels[i + 3] = 255;
    }
  }
  final chromaFile = File('${logDir.path}/chroma_source.rgba');
  await chromaFile.writeAsBytes(chromaPixels);
  Future<Uint8List> exportChroma(colour.ChromaKey key) => _ffmpeg([
        '-hide_banner',
        '-v',
        'error',
        '-f',
        'rawvideo',
        '-pix_fmt',
        'rgba',
        '-s',
        '${width}x$height',
        '-i',
        chromaFile.path,
        '-filter_complex',
        '[0:v]${key.toFfmpegFilters().join(',')},format=rgba[fg];'
            'color=c=blue:s=${width}x$height[bg];'
            '[bg][fg]overlay=0:0,format=rgba[vout]',
        '-map',
        '[vout]',
        '-frames:v',
        '1',
        '-f',
        'rawvideo',
        '-pix_fmt',
        'rgba',
        '-',
      ]);
  final chromaSource = RgbaImage(width, height, chromaPixels);
  Uint8List cpuChroma(colour.ChromaKey key) => renderCpuReference(
        buildGpuPreviewProgram(
          _graph(const []),
          effects: ShaderPreviewEffects(chromaKey: key),
        ),
        chromaSource,
        targetWidth: width,
        targetHeight: height,
      ).pixels;
  final keyNoDespill = colour.ChromaKey(
    keyColor: const colour.RgbColor(0, 255, 0),
    similarity: 0.15,
    blend: 0.1,
    spill: 0,
  );
  await record(
    'chromaNoDespill',
    cpuChroma(keyNoDespill),
    await exportChroma(keyNoDespill),
    shaderCarried: true,
  );
  // Despill: shader model (alpha only, no despill) vs export
  // chromakey+despill. Expected over tolerance on spill pixels ->
  // labelled FFmpeg graph-still fallback in the app.
  final keyDespill = colour.ChromaKey(
    keyColor: const colour.RgbColor(0, 255, 0),
    similarity: 0.15,
    blend: 0.1,
    spill: 0.5,
  );
  await record(
    'chromaDespillModelVsExport',
    cpuChroma(keyNoDespill),
    await exportChroma(keyDespill),
    shaderCarried: false,
  );

  // Grade vignette + sharpen (shader-carried grade).
  final gradeGraph = _graph([
    ColourGradeNode(
      adjustment: colour.ColourAdjustment(vignette: 50, sharpness: 50),
    ),
  ]);
  await record(
    'vignette50Sharpen50',
    cpuGraph(gradeGraph),
    await exportGraph(gradeGraph),
    shaderCarried: true,
  );
  final vignetteGraph = _graph([
    ColourGradeNode(adjustment: colour.ColourAdjustment(vignette: 50)),
  ]);
  await record(
    'vignette50',
    cpuGraph(vignetteGraph),
    await exportGraph(vignetteGraph),
    shaderCarried: true,
  );
  final sharpenGraph = _graph([
    ColourGradeNode(adjustment: colour.ColourAdjustment(sharpness: 50)),
  ]);
  await record(
    'sharpen50',
    cpuGraph(sharpenGraph),
    await exportGraph(sharpenGraph),
    shaderCarried: true,
  );

  // Range effects: blur (export gblur over whole frame) and
  // preset (export colour filters over whole frame).
  final rangeBlurExport = await _ffmpeg([
    '-hide_banner',
    '-v',
    'error',
    ...rawInput(),
    '-vf',
    'gblur=sigma=4,format=rgba',
    '-frames:v',
    '1',
    '-f',
    'rawvideo',
    '-pix_fmt',
    'rgba',
    '-',
  ]);
  await record(
    'rangeBlurSigma4',
    cpuGraph(
      _graph(const []),
      effects: const ShaderPreviewEffects(rangeBlurSigma: 4),
    ),
    rangeBlurExport,
    shaderCarried: true,
  );
  final rangePresetExport = await _ffmpeg([
    '-hide_banner',
    '-v',
    'error',
    ...rawInput(),
    '-vf',
    '${colourFiltersForParams(FilterPreset.warm.params).join(',')},format=rgba',
    '-frames:v',
    '1',
    '-f',
    'rawvideo',
    '-pix_fmt',
    'rgba',
    '-',
  ]);
  await record(
    'rangePresetWarm',
    cpuGraph(
      _graph(const []),
      effects: const ShaderPreviewEffects(rangePreset: FilterPreset.warm),
    ),
    rangePresetExport,
    shaderCarried: true,
  );

  // Grain: deterministic hash-noise model vs FFmpeg temporal
  // noise. The pattern cannot match; measured to justify the
  // FFmpeg graph-still routing.
  final grainGraph = _graph([
    ColourGradeNode(adjustment: colour.ColourAdjustment(grain: 50)),
  ]);
  final grainExport = await exportGraph(grainGraph);
  final grainModel = Uint8List.fromList(sourceBytes);
  final grade = (grainGraph.nodes.single as ColourGradeNode);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      final rgb = applyColourGradeRgb(
        sourceBytes[i] / 255,
        sourceBytes[i + 1] / 255,
        sourceBytes[i + 2] / 255,
        grade,
        u: (x + 0.5) / width,
        v: (y + 0.5) / height,
        pixelX: x,
        pixelY: y,
        frameWidth: width.toDouble(),
        frameHeight: height.toDouble(),
      );
      for (var c = 0; c < 3; c++) {
        grainModel[i + c] = (rgb[c].clamp(0.0, 1.0) * 255).round();
      }
    }
  }
  await record(
    'grain50ModelVsExport',
    grainModel,
    grainExport,
    shaderCarried: false,
  );

  results['toleranceMeanAbsDiff'] = toleranceMeanAbs;
  results['size'] = '${width}x$height';
  results['notRun'] =
      'real GPU/device shader execution; CPU reference math vs FFmpeg';
  await File(
    '${logDir.path}/results.json',
  ).writeAsString('${const JsonEncoder.withIndent('  ').convert(results)}\n');
  final summary = StringBuffer(
    '# Preview parity measurement\n\n'
    'CPU reference (= shader math) vs FFmpeg export, synthetic '
    '${width}x$height synthetic frame (chroma: synthetic '
    'green-screen frame). Tolerance for shader-carried effects: '
    'mean abs diff <= $toleranceMeanAbs/255. Device GPU '
    'execution NOT RUN.\n\n'
    '| Case | Mean abs diff /255 | Max | Route |\n'
    '|---|---|---|---|\n',
  );
  for (final entry in results.entries) {
    final value = entry.value;
    if (value is Map) {
      summary.writeln(
        '| ${entry.key} | ${value['meanAbsDiff']} | '
        '${value['maxAbsDiff']} | '
        '${value['shaderCarried'] == true ? 'shader' : 'FFmpeg graph still (labelled)'} |',
      );
    }
  }
  await File('${logDir.path}/summary.md').writeAsString(summary.toString());
  print(summary);
  if (failures > 0) {
    print('RESULT: FAIL ($failures shader-carried case(s) over tolerance)');
    exit(1);
  }
  print('RESULT: PASS');
}
