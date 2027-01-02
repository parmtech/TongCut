/// Shader-preview parity measurement (parity slice): CPU reference
/// (identical math to the GPU fragment shader) vs FFmpeg export
/// filters, same synthetic frame, same size, for every effect the
/// shader now carries — blur, mask shapes, chroma key +
/// green/blue despill incl. expand (exact point formulas,
/// slice A), range blur/preset, grade vignette + sharpen,
/// baked advanced grade (HSL exact huesaturation model,
/// curves/wheels/LUT), cross-patch NLM denoise approximation,
/// canvas blur background, whole-frame post — plus grain
/// statistics budgeted (mean/std vs FFmpeg temporal noise)
/// with the pattern diff recorded (different sample of the
/// same distribution, not budgeted).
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
    String? routeLabel,
  }) async {
    final diff = _compare(cpuPixels, exportPixels);
    final within = diff.meanAbs <= toleranceMeanAbs;
    if (shaderCarried && !within) failures++;
    results[name] = {
      'meanAbsDiff': double.parse(diff.meanAbs.toStringAsFixed(3)),
      'maxAbsDiff': diff.maxAbs,
      'shaderCarried': shaderCarried,
      'route':
          routeLabel ?? (shaderCarried ? 'shader' : 'measured, not budgeted'),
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

  // Polygon/brush masks (slice F): baked alpha texture sampled
  // bilinearly (shader type 4) vs export geq alpha, over blue.
  final bakedMasks = <String, colour.Mask>{
    'maskPolygon': colour.PolygonMask(
      points: const [
        (x: 0.2, y: 0.15),
        (x: 0.75, y: 0.3),
        (x: 0.6, y: 0.85),
        (x: 0.3, y: 0.7),
      ],
      feather: 0.04,
    ),
    'maskBrush': colour.BrushMask(
      strokes: [
        colour.BrushStroke(
          points: const [
            (x: 0.25, y: 0.3),
            (x: 0.55, y: 0.55),
            (x: 0.8, y: 0.4)
          ],
          radius: 0.12,
        ),
        colour.BrushStroke(
          points: const [(x: 0.55, y: 0.55)],
          radius: 0.07,
          erase: true,
        ),
      ],
      feather: 0.03,
    ),
  };
  for (final entry in bakedMasks.entries) {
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
    final baked = bakeMaskAlpha(
      entry.value,
      canvasWidth: width,
      canvasHeight: height,
    );
    final model = Uint8List(width * height * 4);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final i = (y * width + x) * 4;
        final a = baked.sampleAlpha((x + 0.5) / width, (y + 0.5) / height);
        model[i] = (sourceBytes[i] * a).round();
        model[i + 1] = (sourceBytes[i + 1] * a).round();
        model[i + 2] = (sourceBytes[i + 2] * a + 255 * (1 - a)).round();
        model[i + 3] = 255;
      }
    }
    await record(entry.key, model, exportBytes, shaderCarried: true);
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
  // Green despill: shader point model fitted to FFmpeg
  // despill=type=green:expand=0 vs export chromakey+despill.
  // Blue despill / expand>0 stay on the labelled graph still.
  final keyDespill = colour.ChromaKey(
    keyColor: const colour.RgbColor(0, 255, 0),
    similarity: 0.15,
    blend: 0.1,
    spill: 0.5,
  );
  await record(
    'chromaGreenDespill',
    cpuChroma(keyDespill),
    await exportChroma(keyDespill),
    shaderCarried: true,
  );
  // Slice A: green expand + blue despill/expand are exact
  // point formulas in the shader (measured on a 400-colour
  // grid vs FFmpeg despill: mean <= 0.14/255, max 1/255);
  // here through the full chromakey+despill export chain.
  final keyGreenExpand = colour.ChromaKey(
    keyColor: const colour.RgbColor(0, 255, 0),
    similarity: 0.15,
    blend: 0.1,
    spill: 0.5,
    spillExpand: 0.5,
  );
  await record(
    'chromaGreenDespillExpand',
    cpuChroma(keyGreenExpand),
    await exportChroma(keyGreenExpand),
    shaderCarried: true,
  );
  // Blue-screen variant frame (blue bg, warm subject, bluish
  // mixed block) for blue despill.
  final bluePixels = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      var rgb = [0, 0, 255];
      if (x >= 80 && x < 240 && y >= 60 && y < 180) rgb = [200, 140, 50];
      if (x >= 110 && x < 170 && y >= 90 && y < 150) rgb = [100, 160, 220];
      bluePixels[i] = rgb[0];
      bluePixels[i + 1] = rgb[1];
      bluePixels[i + 2] = rgb[2];
      bluePixels[i + 3] = 255;
    }
  }
  final blueFile = File('${logDir.path}/chroma_blue_source.rgba');
  await blueFile.writeAsBytes(bluePixels);
  Future<Uint8List> exportBlue(colour.ChromaKey key) => _ffmpeg([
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
        blueFile.path,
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
  Uint8List cpuBlue(colour.ChromaKey key) => renderCpuReference(
        buildGpuPreviewProgram(
          _graph(const []),
          effects: ShaderPreviewEffects(chromaKey: key),
        ),
        RgbaImage(width, height, bluePixels),
        targetWidth: width,
        targetHeight: height,
      ).pixels;
  for (final (name, expand) in [
    ('chromaBlueDespill', 0.0),
    ('chromaBlueDespillExpand', 0.5),
  ]) {
    final key = colour.ChromaKey(
      keyColor: const colour.RgbColor(0, 0, 255),
      similarity: 0.15,
      blend: 0.1,
      spill: 0.5,
      spillExpand: expand,
    );
    await record(name, cpuBlue(key), await exportBlue(key),
        shaderCarried: true);
  }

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

  // Grain: hash-noise model vs FFmpeg temporal noise. Pattern
  // cannot match (different sample, same measured amplitude);
  // recorded for the amplitude label, not budgeted.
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
    'grain50PatternDiff',
    grainModel,
    grainExport,
    shaderCarried: false,
    routeLabel: 'shader grain (pattern diff recorded, not budgeted)',
  );
  // Grain statistics budget (slice A): the pattern is a
  // different temporal sample, but its distribution must
  // match FFmpeg noise: std of (output - source) within
  // 1.5/255. Mean delta is recorded, not budgeted: export
  // carries a constant ~-2/255 YUV limited-range conversion
  // bias (measured flat-frame at alls 12/30/60) that is not
  // grain. CPU/shader/export grain patterns are different
  // samples (SkSL rejects integer hash; see shader note).
  ({double mean, double std}) grainStats(Uint8List out) {
    var sum = 0.0;
    var sumSq = 0.0;
    var count = 0;
    for (var i = 0; i < out.length; i += 4) {
      for (var c = 0; c < 3; c++) {
        final d = (out[i + c] - sourceBytes[i + c]).toDouble();
        sum += d;
        sumSq += d * d;
        count++;
      }
    }
    final mean = sum / count;
    return (mean: mean, std: math.sqrt(sumSq / count - mean * mean));
  }

  final modelStats = grainStats(grainModel);
  final exportStats = grainStats(grainExport);
  // Per-channel std (slice F YUV-plane grain model): export
  // R/G/B std differ (YUV conversion coefficients); the model
  // must match each channel, not just the aggregate.
  List<double> channelStds(Uint8List out) => [
        for (var c = 0; c < 3; c++)
          () {
            var sum = 0.0;
            var sumSq = 0.0;
            var count = 0;
            for (var i = c; i < out.length; i += 4) {
              final d = (out[i] - sourceBytes[i]).toDouble();
              sum += d;
              sumSq += d * d;
              count++;
            }
            final mean = sum / count;
            return math.sqrt(sumSq / count - mean * mean);
          }(),
      ];
  final modelChannelStds = channelStds(grainModel);
  final exportChannelStds = channelStds(grainExport);
  var maxChannelStdDelta = 0.0;
  for (var c = 0; c < 3; c++) {
    maxChannelStdDelta = math.max(
      maxChannelStdDelta,
      (modelChannelStds[c] - exportChannelStds[c]).abs(),
    );
  }
  print(
    'grain50ChannelStds: model '
    '${modelChannelStds.map((v) => v.toStringAsFixed(2)).join('/')} '
    'export '
    '${exportChannelStds.map((v) => v.toStringAsFixed(2)).join('/')} '
    'max delta ${maxChannelStdDelta.toStringAsFixed(3)}/255',
  );
  if (maxChannelStdDelta > 1.5) failures++;
  results['grain50ChannelStds'] = {
    'meanAbsDiff': double.parse(maxChannelStdDelta.toStringAsFixed(3)),
    'maxAbsDiff': 0,
    'shaderCarried': true,
    'route': 'shader grain per-channel std (budgeted 1.5, slice F '
        'YUV-plane model)',
    'withinTolerance': maxChannelStdDelta <= 1.5,
  };
  final meanDelta = (modelStats.mean - exportStats.mean).abs();
  final stdDelta = (modelStats.std - exportStats.std).abs();
  final grainStatsOk = stdDelta <= 1.5;
  if (!grainStatsOk) failures++;
  results['grain50Stats'] = {
    'meanAbsDiff': double.parse(stdDelta.toStringAsFixed(3)),
    'maxAbsDiff': double.parse(meanDelta.toStringAsFixed(3)),
    'shaderCarried': true,
    'route': 'shader grain stats (std delta budgeted 1.5, mean '
        'delta recorded = YUV bias; model std '
        '${modelStats.std.toStringAsFixed(2)}, '
        'export std ${exportStats.std.toStringAsFixed(2)})',
    'withinTolerance': grainStatsOk,
  };
  print(
    'grain50Stats: std delta ${stdDelta.toStringAsFixed(3)}/255 '
    'mean delta ${meanDelta.toStringAsFixed(3)}/255 '
    '${grainStatsOk ? 'OK' : 'OVER TOLERANCE'}',
  );

  // Slice 9: live shader grade. Advanced point grade (exposure /
  // temperature / HSL / curves / wheels) baked into the preview
  // lattice vs the FFmpeg export grade chain.
  final advancedGraph = _graph([
    ColourGradeNode(
      adjustment: colour.ColourAdjustment(
        exposure: 30,
        temperature: 25,
        highlights: -20,
        shadows: 20,
        fade: 15,
      ),
      hsl: colour.HslAdjustments({
        colour.HueBand.red: colour.HslBandAdjustment(saturation: -40),
        colour.HueBand.green: colour.HslBandAdjustment(hue: 20),
      }),
      curves: colour.CurveSet(
        master: colour.ToneCurve([
          colour.CurvePoint(0, 0),
          colour.CurvePoint(0.5, 0.62),
          colour.CurvePoint(1, 1),
        ]),
      ),
      wheels: colour.ColourWheels(
        lift: colour.ColourWheel(x: 0.4, y: -0.2),
        gain: colour.ColourWheel(x: -0.3, y: 0.3),
      ),
    ),
  ]);
  // Slice A: HSL preview is the exact FFmpeg huesaturation
  // point model (measured on a 300-colour grid: single-band
  // mean <= 0.05/255; extreme six-band sequential mean
  // 0.26/255 in RGB). Residual diff here is the export
  // chain's YUV420 conversion + 33^3 lattice interpolation.
  final hslExtremeGraph = _graph([
    ColourGradeNode(
      hsl: colour.HslAdjustments({
        colour.HueBand.red: colour.HslBandAdjustment(
          hue: 60,
          saturation: 80,
          lightness: 30,
        ),
        colour.HueBand.yellow: colour.HslBandAdjustment(
          hue: -50,
          saturation: -70,
          lightness: -20,
        ),
        colour.HueBand.green: colour.HslBandAdjustment(
          hue: 45,
          saturation: 90,
          lightness: 25,
        ),
        colour.HueBand.cyan: colour.HslBandAdjustment(
          hue: -60,
          saturation: 60,
          lightness: -30,
        ),
        colour.HueBand.blue: colour.HslBandAdjustment(
          hue: 55,
          saturation: -80,
          lightness: 35,
        ),
        colour.HueBand.magenta: colour.HslBandAdjustment(
          hue: -45,
          saturation: 75,
          lightness: -25,
        ),
      }),
    ),
  ]);
  await record(
    'hslExtremeSixBand',
    cpuGraph(hslExtremeGraph),
    await exportGraph(hslExtremeGraph),
    shaderCarried: true,
  );
  // Extreme combined grade, budgeted since slice F: the
  // ~25/255 diff was (1) CPU clamping between exposure/
  // temperature where FFmpeg carries >1 headroom, (2) the
  // colorbalance highlight-weight table tail (8-bit clipping
  // artefact; weights plateau to white), and (3) FFmpeg
  // colorbalance pl=1 collapsing to grey when a channel
  // leaves 0..1, now modelled. Breakdown cases below keep
  // the diff attributable.
  final advancedNoHslGraph = _graph([
    ColourGradeNode(
      adjustment: colour.ColourAdjustment(
        exposure: 30,
        temperature: 25,
        highlights: -20,
        shadows: 20,
        fade: 15,
      ),
      curves: colour.CurveSet(
        master: colour.ToneCurve([
          colour.CurvePoint(0, 0),
          colour.CurvePoint(0.5, 0.62),
          colour.CurvePoint(1, 1),
        ]),
      ),
      wheels: colour.ColourWheels(
        lift: colour.ColourWheel(x: 0.4, y: -0.2),
        gain: colour.ColourWheel(x: -0.3, y: 0.3),
      ),
    ),
  ]);
  await record(
    'advancedGradeNoHsl',
    cpuGraph(advancedNoHslGraph),
    await exportGraph(advancedNoHslGraph),
    shaderCarried: true,
    routeLabel: 'shader (combined-grade breakdown, budgeted slice F)',
  );
  final hslModerateGraph = _graph([
    ColourGradeNode(
      hsl: colour.HslAdjustments({
        colour.HueBand.red: colour.HslBandAdjustment(saturation: -40),
        colour.HueBand.green: colour.HslBandAdjustment(hue: 20),
      }),
    ),
  ]);
  await record(
    'hslModerateBands',
    cpuGraph(hslModerateGraph),
    await exportGraph(hslModerateGraph),
    shaderCarried: true,
  );
  await record(
    'advancedGradeBakedExtremeHsl',
    cpuGraph(advancedGraph),
    await exportGraph(advancedGraph),
    shaderCarried: true,
    routeLabel: 'shader (combined grade budgeted slice F)',
  );

  // Slice 9: .cube LUT grade baked into the same lattice vs
  // export lut3d. Warm-shift LUT written here (own synthetic).
  final lutFile = File('${logDir.path}/warm.cube');
  final lutText = StringBuffer('LUT_3D_SIZE 17\n');
  for (var b = 0; b < 17; b++) {
    for (var g = 0; g < 17; g++) {
      for (var r = 0; r < 17; r++) {
        lutText.writeln(
          '${(r / 16 * 1.1).clamp(0, 1)} ${g / 16} ${(b / 16 * 0.85)}',
        );
      }
    }
  }
  await lutFile.writeAsString(lutText.toString());
  final lutGraph = _graph([
    ColourGradeNode(
      adjustment: colour.ColourAdjustment(exposure: 10),
      lutPath: lutFile.path,
      lutIntensity: 0.8,
    ),
  ]);
  await record(
    'lutGradeBaked',
    renderCpuReference(
      buildGpuPreviewProgram(
        lutGraph,
        lutsByPath: {
          lutFile.path: colour.CubeLut.parse(lutText.toString()),
        },
      ),
      source,
      targetWidth: width,
      targetHeight: height,
      lutsByPath: {lutFile.path: colour.CubeLut.parse(lutText.toString())},
    ).pixels,
    await exportGraph(lutGraph),
    shaderCarried: true,
  );

  // Slice 9: denoise bilateral approximation vs export nlmeans
  // on a deterministically noised copy of the synthetic frame.
  final noisyBytes = Uint8List.fromList(sourceBytes);
  var seed = 12345;
  for (var i = 0; i < noisyBytes.length; i += 4) {
    for (var c = 0; c < 3; c++) {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      final noise = (seed % 41) - 20;
      noisyBytes[i + c] = (noisyBytes[i + c] + noise).clamp(0, 255);
    }
  }
  final noisyFile = File('${logDir.path}/noisy_source.rgba');
  await noisyFile.writeAsBytes(noisyBytes);
  final noisy = RgbaImage(width, height, noisyBytes);
  for (final strength in [6.0, 10.0, 20.0]) {
    final graph = _graph([DenoiseNode(strength: strength)]);
    final compiled = compileGraph(graph, const RenderTarget(width, height));
    final exportBytes = await _ffmpeg([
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
      noisyFile.path,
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
    await record(
      'denoiseCrossPatchS${strength.toInt()}',
      renderCpuReference(
        buildGpuPreviewProgram(graph),
        noisy,
        targetWidth: width,
        targetHeight: height,
      ).pixels,
      exportBytes,
      shaderCarried: true,
    );
  }

  // Slice 9: canvas blur background (portrait canvas, landscape
  // source) vs export cover/gblur/dim composition.
  final canvasGraph = RenderGraph(
    source: const SourceClip(
      inputPath: 'testsrc2',
      width: width,
      height: height,
      duration: Duration(milliseconds: 40),
      hasAudio: false,
    ),
    canvas: const RenderCanvas(
      width: 240,
      height: 320,
      backgroundKind: CanvasBackgroundKind.blur,
      backgroundBlurSigma: 12,
      backgroundDim: 0.3,
    ),
    nodes: const [],
  );
  final canvasCompiled = compileGraph(
    canvasGraph,
    const RenderTarget(240, 320),
  );
  final canvasExport = await _ffmpeg([
    '-hide_banner',
    '-v',
    'error',
    ...rawInput(),
    '-filter_complex',
    canvasCompiled.filterComplex,
    '-map',
    canvasCompiled.videoLabel,
    '-frames:v',
    '1',
    '-f',
    'rawvideo',
    '-pix_fmt',
    'rgba',
    '-',
  ]);
  final canvasCpu = renderCpuReference(
    buildGpuPreviewProgram(canvasGraph),
    source,
    targetWidth: 240,
    targetHeight: 320,
  ).pixels;
  // _compare assumes equal length; both are 240x320 here.
  await record(
    'canvasBlurBackground',
    canvasCpu,
    canvasExport,
    shaderCarried: true,
  );

  // Slice 9: whole-frame post (adjustment layer + range preset)
  // over a composited frame with a bright overlay/text block,
  // vs the same FFmpeg filters over the whole frame.
  final stageBytes = Uint8List.fromList(sourceBytes);
  for (var y = 180; y < 220; y++) {
    for (var x = 60; x < 260; x++) {
      final i = (y * width + x) * 4;
      stageBytes[i] = 250;
      stageBytes[i + 1] = 240;
      stageBytes[i + 2] = 30;
    }
  }
  final stageFile = File('${logDir.path}/stage_source.rgba');
  await stageFile.writeAsBytes(stageBytes);
  final wholeProgram = buildGpuPreviewProgram(
    _graph(const []),
    effects: ShaderPreviewEffects(
      rangePreset: FilterPreset.warm,
      adjustmentLayers: [
        AdjustmentLayerPreview(
          grade: ColourGradeNode(
            adjustment: colour.ColourAdjustment(exposure: 25),
            curves: colour.CurveSet(
              master: colour.ToneCurve([
                colour.CurvePoint(0, 0),
                colour.CurvePoint(0.5, 0.6),
                colour.CurvePoint(1, 1),
              ]),
            ),
          ),
          opacity: 0.7,
        ),
      ],
    ),
    wholeFramePost: true,
  );
  final wholeCpu = renderWholeFrameCpuReference(
    wholeProgram.wholeFrame!,
    RgbaImage(width, height, stageBytes),
  ).pixels;
  final wholeExport = await _ffmpeg([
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
    stageFile.path,
    '-filter_complex',
    '[0:v]${colourFiltersForParams(FilterPreset.warm.params).join(',')},'
        'split[a][b];'
        "[a]exposure=exposure=0.5,curves=master='0/0 0.5/0.6 1/1'"
        ':interp=pchip[g];'
        // Export adjustment blend: graded bottom, original on
        // top at 1-opacity (adjustment_layer.dart).
        '[b][g]blend=all_mode=normal:all_opacity=0.3,format=rgba[vout]',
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
    'wholeFrameAdjustment',
    wholeCpu,
    wholeExport,
    shaderCarried: true,
  );

  // Slice H library-stack shader ops vs the export preset
  // fragments at strength 0.7 (filter strings mirror
  // apps/tongcut effect_library.dart presets; the app tests
  // pin those strings, this tool measures the shader math).
  Future<void> libraryCase(
    String name,
    List<LibraryPreviewOp> ops,
    String filterComplex,
  ) async {
    final exportBytes = await _ffmpeg([
      '-hide_banner',
      '-v',
      'error',
      ...rawInput(),
      '-filter_complex',
      filterComplex,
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
      name,
      cpuGraph(
        _graph(const []),
        effects: ShaderPreviewEffects(libraryOps: ops),
      ),
      exportBytes,
      shaderCarried: true,
      routeLabel: 'shader library op (slice H)',
    );
  }

  LibraryPreviewOp libOp(LibraryPreviewOpKind kind, {double param = 0}) =>
      LibraryPreviewOp(kind, 0.7, param: param);
  await libraryCase(
    'librarySepia',
    [libOp(LibraryPreviewOpKind.sepia)],
    '[0:v]colorchannelmixer=rr=0.5751:rg=0.5383:rb=0.1323'
        ':gr=0.2443:gg=0.7802:gb=0.1176:br=0.1904:bg=0.3738:bb=0.3917'
        ',format=rgba[vout]',
  );
  await libraryCase(
    'libraryInvert',
    [libOp(LibraryPreviewOpKind.invert)],
    '[0:v]split[a][b];[b]lutrgb=r=negval:g=negval:b=negval[fx];'
        '[a][fx]blend=all_mode=normal:all_opacity=0.3,format=rgba[vout]',
  );
  await libraryCase(
    'libraryPosterize',
    [libOp(LibraryPreviewOpKind.posterize)],
    "[0:v]lutrgb=r='floor(val/53)*53':g='floor(val/53)*53'"
        ":b='floor(val/53)*53',format=rgba[vout]",
  );
  await libraryCase(
    'libraryRgbSplit',
    [libOp(LibraryPreviewOpKind.rgbSplit)],
    '[0:v]rgbashift=rh=10:bh=-10,format=rgba[vout]',
  );
  await libraryCase(
    'libraryPixelate',
    [libOp(LibraryPreviewOpKind.pixelate)],
    '[0:v]pixelize=w=23:h=23:planes=7,format=rgba[vout]',
  );
  await libraryCase(
    'librarySketch',
    [libOp(LibraryPreviewOpKind.sketch)],
    '[0:v]format=gray,edgedetect=low=0.064:high=0.21,format=yuv420p,'
        'lutrgb=r=negval:g=negval:b=negval,format=rgba[vout]',
  );
  await libraryCase(
    'libraryThermal',
    [libOp(LibraryPreviewOpKind.thermal)],
    '[0:v]format=yuv420p,split[a][b];[b]pseudocolor=preset=turbo[fx];'
        '[a][fx]blend=all_mode=normal:all_opacity=0.3,format=rgba[vout]',
  );
  await libraryCase(
    'libraryDreamGlow',
    [libOp(LibraryPreviewOpKind.dreamGlow)],
    '[0:v]format=yuv420p,split[a][b];[b]gblur=sigma=15.2[fx];'
        '[a][fx]blend=all_mode=screen:all_opacity=0.365,format=rgba[vout]',
  );
  await libraryCase(
    'libraryDuotone',
    [libOp(LibraryPreviewOpKind.duotone)],
    '[0:v]split[a][b];[b]format=gray,'
        "lutrgb=r='24+val*0.82':g='24+val*0.79':b='28+val*0.36',"
        'format=yuv420p[fx];'
        '[a][fx]blend=all_mode=normal:all_opacity=0.3,format=rgba[vout]',
  );
  await libraryCase(
    'librarySilhouette',
    [libOp(LibraryPreviewOpKind.silhouette)],
    '[0:v]split[a][b];[b]format=gray,'
        "lutrgb=r='if(gt(val,108),232,24)':g='if(gt(val,108),226,24)'"
        ":b='if(gt(val,108),119,28)',format=yuv420p[fx];"
        '[a][fx]blend=all_mode=normal:all_opacity=0.195,format=rgba[vout]',
  );
  await libraryCase(
    'libraryBackdropBlur',
    [libOp(LibraryPreviewOpKind.backdropBlur)],
    '[0:v]format=yuv420p,split=4[orig][centre][surrin][maskin];'
        '[surrin]gblur=sigma=15.2[surr];'
        '[maskin]format=gray,'
        "geq=lum='255*clip(1.6-2.2*sqrt(pow((X/W-0.5)/0.42,2)"
        "+pow((Y/H-0.52)/0.46,2)),0,1)'[mask];"
        '[surr][centre][mask]maskedmerge[merged];'
        '[orig][merged]blend=all_mode=normal:all_opacity=0.195'
        ',format=rgba[vout]',
  );
  await libraryCase(
    'libraryStackSepiaPosterize',
    [
      libOp(LibraryPreviewOpKind.sepia),
      libOp(LibraryPreviewOpKind.posterize),
    ],
    '[0:v]colorchannelmixer=rr=0.5751:rg=0.5383:rb=0.1323'
        ':gr=0.2443:gg=0.7802:gb=0.1176:br=0.1904:bg=0.3738:bb=0.3917,'
        "lutrgb=r='floor(val/53)*53':g='floor(val/53)*53'"
        ":b='floor(val/53)*53',format=rgba[vout]",
  );
  // Range library stack through the whole-frame pass.
  {
    final program = buildGpuPreviewProgram(
      _graph(const []),
      effects: ShaderPreviewEffects(
        rangeLibraryOps: [libOp(LibraryPreviewOpKind.sepia)],
      ),
      wholeFramePost: true,
    );
    final exportBytes = await _ffmpeg([
      '-hide_banner',
      '-v',
      'error',
      ...rawInput(),
      '-vf',
      'colorchannelmixer=rr=0.5751:rg=0.5383:rb=0.1323'
          ':gr=0.2443:gg=0.7802:gb=0.1176:br=0.1904:bg=0.3738:bb=0.3917'
          ',format=rgba',
      '-frames:v',
      '1',
      '-f',
      'rawvideo',
      '-pix_fmt',
      'rgba',
      '-',
    ]);
    await record(
      'libraryRangeSepiaWholeFrame',
      renderWholeFrameCpuReference(program.wholeFrame!, source).pixels,
      exportBytes,
      shaderCarried: true,
      routeLabel: 'whole-frame library op (slice H)',
    );
  }

  // Slice H split-lattice bake error: extreme combined grade
  // sampled from the baked lattice vs exact point math on a
  // dense offset grid (single 49^3 vs split 65^3).
  {
    final grade = (advancedGraph.nodes.single as ColourGradeNode);
    List<double> op(double r, double g, double b, bool grey,
            {void Function(double)? onMargin}) =>
        applyColourGradeRgb(r, g, b, grade,
            pointOnly: true, greyBranch: grey, onGreyMargin: onMargin);
    final single = bakeGradeLut((r, g, b) => op(r, g, b, true));
    final split = bakeGradeLut(
      (r, g, b) => op(r, g, b, true),
      size: 65,
      smoothPointOp: (r, g, b) => op(r, g, b, false),
      marginOp: (r, g, b) {
        var margin = double.infinity;
        op(r, g, b, true, onMargin: (m) {
          if (m < margin) margin = m;
        });
        return margin;
      },
    );
    ({double mean, double max}) bakeError(BakedGradeLut lut) {
      var sum = 0.0;
      var maxDiff = 0.0;
      var count = 0;
      for (var bi = 0; bi <= 32; bi++) {
        for (var gi = 0; gi <= 32; gi++) {
          for (var ri = 0; ri <= 32; ri++) {
            final r = (ri + 0.37) / 33;
            final g = (gi + 0.53) / 33;
            final b = (bi + 0.71) / 33;
            final exact = op(r, g, b, true);
            final sampled = lut.sample(r, g, b);
            for (var c = 0; c < 3; c++) {
              final d = (exact[c] - sampled[c]).abs() * 255;
              sum += d;
              maxDiff = math.max(maxDiff, d);
              count++;
            }
          }
        }
      }
      return (mean: sum / count, max: maxDiff);
    }

    final singleError = bakeError(single);
    final splitError = bakeError(split);
    print(
      'gradeLatticeSplit: single49 mean '
      '${singleError.mean.toStringAsFixed(3)} max '
      '${singleError.max.toStringAsFixed(1)}; split65 mean '
      '${splitError.mean.toStringAsFixed(3)} max '
      '${splitError.max.toStringAsFixed(1)} (max is the '
      'discontinuity jump inside the boundary cell, recorded)',
    );
    if (!split.split || splitError.mean > 0.6) failures++;
    results['gradeLatticeSplit'] = {
      'meanAbsDiff': double.parse(splitError.mean.toStringAsFixed(3)),
      'maxAbsDiff': double.parse(splitError.max.toStringAsFixed(1)),
      'shaderCarried': true,
      'route': 'split 65^3 lattice bake vs exact point math '
          '(single 49^3 mean ${singleError.mean.toStringAsFixed(3)}; '
          'budget mean 0.6, slice H)',
      'withinTolerance': split.split && splitError.mean <= 0.6,
    };
  }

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
        '${value['maxAbsDiff']} | ${value['route']} |',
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
