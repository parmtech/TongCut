/// Preview parity slice 9: baked grade LUT (HSL/curves/wheels/
/// LUT live in shader), canvas blur/image background, green
/// despill, grain amplitude, cross-patch NLM denoise model, and the
/// whole-frame range/adjustment pass over overlay/text pixels.
/// FFmpeg-vs-model numbers are measured by
/// tool/preview_parity_check.dart and recorded in
/// docs/PREVIEW_PARITY.md; these tests pin the model behaviour
/// and honest routing.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_render/tongcut_render.dart';

import '../harness.dart';

RenderGraph _graph(
  List<EffectNode> nodes, {
  int width = 64,
  int height = 48,
  RenderCanvas? canvas,
}) =>
    RenderGraph(
      source: SourceClip(
        inputPath: 'clip.mp4',
        width: width,
        height: height,
        duration: const Duration(seconds: 2),
      ),
      canvas: canvas ??
          RenderCanvas(
            width: width,
            height: height,
            backgroundColorArgb: 0xFF0000FF,
          ),
      nodes: nodes,
    );

void registerPreviewParity2Suite(Harness h) {
  h.test('baked LUT tracks exact grade point math within tolerance', () {
    final grade = ColourGradeNode(
      adjustment: colour.ColourAdjustment(
        exposure: 30,
        temperature: 40,
        tint: -20,
        highlights: 30,
        shadows: -25,
        fade: 20,
      ),
      hsl: colour.HslAdjustments({
        colour.HueBand.red: colour.HslBandAdjustment(
          hue: 20,
          saturation: 60,
          lightness: 10,
        ),
        colour.HueBand.green: colour.HslBandAdjustment(saturation: -50),
        colour.HueBand.blue: colour.HslBandAdjustment(hue: -30),
      }),
      curves: colour.CurveSet(
        master: colour.ToneCurve([
          colour.CurvePoint(0, 0.05),
          colour.CurvePoint(0.35, 0.3),
          colour.CurvePoint(0.7, 0.85),
          colour.CurvePoint(1, 0.95),
        ]),
        red: colour.ToneCurve([
          colour.CurvePoint(0, 0),
          colour.CurvePoint(0.5, 0.65),
          colour.CurvePoint(1, 1),
        ]),
      ),
      wheels: colour.ColourWheels(
        lift: colour.ColourWheel(x: 0.5, y: -0.3),
        gamma: colour.ColourWheel(x: -0.4, luminance: 0.2),
        gain: colour.ColourWheel(y: 0.6),
      ),
    );
    final program = buildGpuPreviewProgram(_graph([grade]));
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    final lut = program.preLut!;
    var sum = 0.0;
    var maxDiff = 0.0;
    var count = 0;
    // Off-lattice sample grid (lattice points are exact by
    // construction; interpolation error lives between them).
    for (var ri = 0; ri <= 16; ri++) {
      for (var gi = 0; gi <= 16; gi++) {
        for (var bi = 0; bi <= 16; bi++) {
          final r = (ri + 0.37) / 17;
          final g = (gi + 0.53) / 17;
          final b = (bi + 0.71) / 17;
          final exact = applyColourGradeRgb(r, g, b, grade, pointOnly: true);
          final baked = lut.sample(r, g, b);
          for (var c = 0; c < 3; c++) {
            final d = (exact[c] - baked[c]).abs() * 255;
            sum += d;
            maxDiff = math.max(maxDiff, d);
            count++;
          }
        }
      }
    }
    final mean = sum / count;
    // Slice H split lattice: collapse-capable grades bake at
    // 65^3 with exact/smooth/margin thirds, so interpolation
    // no longer mixes across the FFmpeg colorbalance pl=1
    // grey discontinuity. Mean must beat the slice-F single
    // 49^3 tolerance (2.5/255); max remains the discontinuity
    // jump itself for points inside the boundary cell whose
    // interpolated margin sign is wrong, so it is recorded
    // with a jump-sized bound, not hidden. Frame-level
    // combined-grade parity is measured in the parity tool.
    h.expectTrue(lut.split, 'collapse-capable grade must split-bake');
    h.expectEq(lut.size, 65);
    h.expectEq(lut.stripHeight, 195);
    h.expectTrue(mean <= 2.5, 'bake mean diff $mean/255');
    h.expectTrue(maxDiff <= 125.0, 'bake max diff $maxDiff/255');
  });

  h.test('identity bake is exact; hash is content-stable', () {
    final a = identityGradeLut;
    final b = identityGradeLut;
    h.expectEq(a.hash, b.hash);
    final sample = a.sample(0.25, 0.5, 0.75);
    h.expectClose(sample[0], 0.25, 1 / 255);
    h.expectClose(sample[1], 0.5, 1 / 255);
    h.expectClose(sample[2], 0.75, 1 / 255);
    h.expectEq(a.stripWidth, bakedGradeLutSize * bakedGradeLutSize);
    h.expectEq(a.stripHeight, bakedGradeLutSize);
  });

  h.test('grain amplitude matches measured FFmpeg noise', () {
    // grain 50 -> alls=30 -> uniform amplitude 30/255
    // (re-measured slice A; earlier alls/2 understated 2x).
    h.expectClose(grainAmplitudeFor(50), 30 / 255, 1e-9);
    h.expectClose(grainAmplitudeFor(0), 0, 1e-9);
    h.expectClose(grainAmplitudeFor(100), 60 / 255, 1e-9);
    // Hash noise distribution: mean ~0, std ~ amp/sqrt(3),
    // channels independent.
    var sum = 0.0;
    var sumSq = 0.0;
    var cross = 0.0;
    const n = 128;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        final v = grainHashNoise(x, y, 0, 3);
        sum += v;
        sumSq += v * v;
        cross += v * grainHashNoise(x, y, 1, 3);
      }
    }
    final mean = sum / (n * n);
    final std = math.sqrt(sumSq / (n * n) - mean * mean);
    h.expectTrue(mean.abs() < 0.02, 'grain mean $mean');
    h.expectClose(std, 1 / math.sqrt(3), 0.02);
    h.expectTrue((cross / (n * n)).abs() < 0.02, 'channel cross $cross');
    // CPU grain render: flat frame gains noise, mean preserved.
    final program = buildGpuPreviewProgram(
      _graph([
        ColourGradeNode(adjustment: colour.ColourAdjustment(grain: 50)),
      ]),
    );
    final out = renderCpuReference(
      program,
      RgbaImage.solid(64, 48, 128, 128, 128),
      targetWidth: 64,
      targetHeight: 48,
    );
    var outSum = 0.0;
    var outSq = 0.0;
    for (var i = 0; i < out.pixels.length; i += 4) {
      final d = out.pixels[i] - 128;
      outSum += d;
      outSq += d * d;
    }
    final pixels = 64 * 48;
    h.expectTrue((outSum / pixels).abs() < 1.5, 'mean ${outSum / pixels}');
    final outStd = math.sqrt(outSq / pixels);
    // Uniform +-30 std = 17.32 (FFmpeg export aggregate std
    // ~17 at alls=30, slice A re-measurement).
    h.expectClose(outStd, 17.32, 2.4);
  });

  h.test('green despill formula pixels', () {
    // Fitted: g' = min(g, mix*r + (1-mix)*b).
    h.expectListEq(despillGreenRgb(0.4, 0.8, 0.4, 0.5), [0.4, 0.4, 0.4]);
    h.expectListEq(despillGreenRgb(0.8, 0.4, 0.2, 0.5), [0.8, 0.4, 0.2]);
    final out = despillGreenRgb(0.12, 0.78, 0.35, 0.5);
    h.expectClose(out[1], 0.235, 1e-9);
    // Slice A exact formulas (400-colour grid vs FFmpeg
    // despill: mean <= 0.14/255, max 1/255). Green expand:
    // g' = min(g, mix*r + (1-mix)*(1-expand)*b).
    final greenExpand = despillRgb(
      0.4,
      0.8,
      0.4,
      mix: 0.5,
      expand: 0.5,
      blueScreen: false,
    );
    h.expectClose(greenExpand[1], 0.3, 1e-9);
    // Blue: g' = clamp(min(g, mix*r +
    // ((2-mix)-expand*(1-mix))*g - b), 0, 1); only green lowers.
    final blue = despillRgb(
      0.4,
      0.8,
      0.9,
      mix: 0.5,
      expand: 0,
      blueScreen: true,
    );
    h.expectClose(blue[1], 0.5, 1e-9);
    h.expectEq(blue[0], 0.4);
    h.expectEq(blue[2], 0.9);
    final blueExpand = despillRgb(
      0.4,
      0.8,
      0.9,
      mix: 0.5,
      expand: 0.5,
      blueScreen: true,
    );
    h.expectClose(blueExpand[1], 0.3, 1e-9);
    // Blue despill never raises green or touches r/b.
    final untouched = despillRgb(
      0.8,
      0.2,
      0.1,
      mix: 0.5,
      expand: 0.5,
      blueScreen: true,
    );
    h.expectListEq(untouched, [0.8, 0.2, 0.1]);
    // CPU render: mixed green block despilled, subject intact,
    // pure key transparent over blue background.
    final pixels = Uint8List(64 * 48 * 4);
    for (var y = 0; y < 48; y++) {
      for (var x = 0; x < 64; x++) {
        final i = (y * 64 + x) * 4;
        final rgb =
            x < 20 ? [0, 255, 0] : (x < 44 ? [100, 200, 100] : [200, 100, 50]);
        pixels[i] = rgb[0];
        pixels[i + 1] = rgb[1];
        pixels[i + 2] = rgb[2];
        pixels[i + 3] = 255;
      }
    }
    final program = buildGpuPreviewProgram(
      _graph(const []),
      effects: ShaderPreviewEffects(
        chromaKey: colour.ChromaKey(
          keyColor: const colour.RgbColor(0, 255, 0),
          similarity: 0.15,
          blend: 0.1,
          spill: 0.5,
        ),
      ),
    );
    final frame = renderCpuReference(
      program,
      RgbaImage(64, 48, pixels),
      targetWidth: 64,
      targetHeight: 48,
    );
    h.expectEq(frame.pixelAt(5, 24).sublist(0, 3).join(','), '0,0,255');
    final mixed = frame.pixelAt(32, 24);
    h.expectTrue(mixed[1] < 115, 'despilled mixed $mixed');
    final subject = frame.pixelAt(55, 24);
    h.expectTrue(subject[0] > 190 && subject[1] > 90, 'subject $subject');
  });

  h.test('cross-patch NLM denoise model smooths noise, keeps edges', () {
    h.expectEq(denoiseModelFor(0).blend, 0);
    h.expectTrue(denoiseModelFor(3).blend < denoiseModelFor(6).blend);
    h.expectEq(denoiseModelFor(6).blend, 1.0);
    h.expectTrue(
      denoiseModelFor(20).rangeSigma > denoiseModelFor(6).rangeSigma,
    );
    // Noisy flat + hard edge.
    final pixels = Uint8List(64 * 48 * 4);
    var state = 12345;
    int noise() {
      state = (state * 1103515245 + 12345) & 0x7FFFFFFF;
      return state % 41 - 20;
    }

    for (var y = 0; y < 48; y++) {
      for (var x = 0; x < 64; x++) {
        final i = (y * 64 + x) * 4;
        final base = x < 32 ? 80 : 200;
        final v = (base + noise()).clamp(0, 255);
        pixels[i] = v;
        pixels[i + 1] = v;
        pixels[i + 2] = v;
        pixels[i + 3] = 255;
      }
    }
    final source = RgbaImage(64, 48, pixels);
    double flatStd(RgbaImage img) {
      var sum = 0.0;
      var sumSq = 0.0;
      var n = 0;
      for (var y = 4; y < 44; y++) {
        for (var x = 4; x < 28; x++) {
          final v = img.pixelAt(x, y)[0].toDouble();
          sum += v;
          sumSq += v * v;
          n++;
        }
      }
      final mean = sum / n;
      return math.sqrt(sumSq / n - mean * mean);
    }

    final program = buildGpuPreviewProgram(
      _graph(const [DenoiseNode(strength: 10)]),
    );
    final out = renderCpuReference(
      program,
      source,
      targetWidth: 64,
      targetHeight: 48,
    );
    h.expectTrue(
      flatStd(out) < flatStd(source) * 0.6,
      'std ${flatStd(source)} -> ${flatStd(out)}',
    );
    // Edge preserved: just left of edge stays dark, right bright.
    h.expectTrue(out.pixelAt(30, 24)[0] < 120, '${out.pixelAt(30, 24)}');
    h.expectTrue(out.pixelAt(34, 24)[0] > 170, '${out.pixelAt(34, 24)}');
  });

  h.test('canvas blur background fills letterbox in CPU reference', () {
    // Wide source into square canvas: top/bottom are blurred
    // cover fill (red-ish), centre is the clip.
    final program = buildGpuPreviewProgram(
      _graph(
        const [],
        width: 128,
        height: 64,
        canvas: const RenderCanvas(
          width: 64,
          height: 64,
          backgroundKind: CanvasBackgroundKind.blur,
          backgroundBlurSigma: 8,
          backgroundDim: 0.25,
        ),
      ),
    );
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    final out = renderCpuReference(
      program,
      RgbaImage.solid(128, 64, 200, 40, 40),
      targetWidth: 64,
      targetHeight: 64,
    );
    final top = out.pixelAt(32, 2);
    // Dimmed blurred red: 200 * 0.75 = 150.
    h.expectTrue(top[0] > 130 && top[0] < 170, 'blur bg $top');
    final centre = out.pixelAt(32, 32);
    h.expectTrue(centre[0] > 185, 'clip centre $centre');
  });

  h.test('canvas image background cover + dim in CPU reference', () {
    final program = buildGpuPreviewProgram(
      _graph(
        const [],
        width: 128,
        height: 64,
        canvas: const RenderCanvas(
          width: 64,
          height: 64,
          backgroundKind: CanvasBackgroundKind.image,
          backgroundImagePath: '/bg.jpg',
          backgroundDim: 0.5,
        ),
      ),
      backgroundImageWidth: 32,
      backgroundImageHeight: 32,
    );
    final out = renderCpuReference(
      program,
      RgbaImage.solid(128, 64, 200, 40, 40),
      targetWidth: 64,
      targetHeight: 64,
      backgroundImage: RgbaImage.solid(32, 32, 40, 200, 40),
    );
    final top = out.pixelAt(32, 2);
    h.expectTrue(top[1] > 85 && top[1] < 115, 'image bg dimmed $top');
  });

  h.test('whole-frame pass grades overlay/text pixels + range blur', () {
    // Composited stage: base grey, white text block, red sticker.
    final pixels = Uint8List(64 * 48 * 4);
    for (var y = 0; y < 48; y++) {
      for (var x = 0; x < 64; x++) {
        final i = (y * 64 + x) * 4;
        final rgb = (x > 24 && x < 40 && y > 18 && y < 30)
            ? [255, 255, 255]
            : (x > 50 && y > 36 ? [220, 30, 30] : [90, 90, 90]);
        pixels[i] = rgb[0];
        pixels[i + 1] = rgb[1];
        pixels[i + 2] = rgb[2];
        pixels[i + 3] = 255;
      }
    }
    final stage = RgbaImage(64, 48, pixels);
    final program = buildGpuPreviewProgram(
      _graph(const []),
      effects: ShaderPreviewEffects(
        adjustmentLayers: [
          AdjustmentLayerPreview(
            grade: ColourGradeNode(
              adjustment: colour.ColourAdjustment(exposure: -50),
            ),
          ),
        ],
      ),
      wholeFramePost: true,
    );
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    h.expectTrue(program.wholeFrame != null);
    final out = renderWholeFrameCpuReference(program.wholeFrame!, stage);
    // Exposure -50 = x0.5 over EVERYTHING incl. text/sticker.
    h.expectTrue(out.pixelAt(32, 24)[0] < 150, 'text ${out.pixelAt(32, 24)}');
    h.expectTrue(
        out.pixelAt(57, 42)[0] < 130, 'sticker ${out.pixelAt(57, 42)}');
    h.expectTrue(out.pixelAt(5, 5)[0] < 60, 'base ${out.pixelAt(5, 5)}');
    // Range blur whole-frame: text edge softens.
    final blurProgram = buildGpuPreviewProgram(
      _graph(const []),
      effects: const ShaderPreviewEffects(rangeBlurSigma: 4),
      wholeFramePost: true,
    );
    final blurred = renderWholeFrameCpuReference(
      blurProgram.wholeFrame!,
      stage,
    );
    final edge = blurred.pixelAt(24, 24)[0];
    h.expectTrue(edge > 100 && edge < 230, 'blurred text edge $edge');
    // Uniform layout.
    final floats = program.wholeFrame!.uniformFloatsForSize(
      targetWidth: 64,
      targetHeight: 48,
    );
    h.expectEq(floats.length, wholeFrameUniformFloatCount);
    h.expectEq(
        validateWholeFrameShaderSource(wholeFrameShaderSource).length, 0);
  });

  h.test('whole-frame post skips base-shader post group', () {
    final program = buildGpuPreviewProgram(
      _graph(const []),
      effects: ShaderPreviewEffects(
        rangeBlurSigma: 4,
        rangePreset: FilterPreset.mono,
        adjustmentLayers: [
          AdjustmentLayerPreview(
            grade: ColourGradeNode(
              adjustment: colour.ColourAdjustment(grain: 40, vignette: 30),
            ),
          ),
        ],
      ),
      wholeFramePost: true,
    );
    final floats = program.uniformFloatsForSize(
      targetWidth: 64,
      targetHeight: 48,
      textureWidth: 64,
      textureHeight: 48,
    );
    h.expectEq(floats.length, gpuUniformFloatCount);
    // uGrade at 114: postLutOn zeroed, post grain zeroed.
    h.expectEq(floats[115], 0);
    h.expectEq(floats[117], 0);
    // uSpatial.x combined blur excludes range blur (whole-frame).
    h.expectEq(floats[90], 0);
    // CPU base reference also skips post (no double grade).
    final base = renderCpuReference(
      program,
      RgbaImage.solid(16, 16, 90, 90, 90),
      targetWidth: 16,
      targetHeight: 16,
    );
    h.expectEq(base.pixelAt(8, 8)[0], 90);
  });

  h.test('post sharpness without whole-frame pass refuses honestly', () {
    final program = buildGpuPreviewProgram(
      _graph(const []),
      effects: ShaderPreviewEffects(
        adjustmentLayers: [
          AdjustmentLayerPreview(
            grade: ColourGradeNode(
              adjustment: colour.ColourAdjustment(sharpness: 40),
            ),
          ),
        ],
      ),
    );
    h.expectFalse(program.supported);
    final whole = buildGpuPreviewProgram(
      _graph(const []),
      effects: ShaderPreviewEffects(
        adjustmentLayers: [
          AdjustmentLayerPreview(
            grade: ColourGradeNode(
              adjustment: colour.ColourAdjustment(sharpness: 40),
            ),
          ),
        ],
      ),
      wholeFramePost: true,
    );
    h.expectTrue(whole.supported, '${whole.unsupportedReasons}');
  });
  h.test('slice F: colorbalance pl grey branch + grade headroom', () {
    // FFmpeg colorbalance pl=1 collapses to grey at original
    // lightness when a channel leaves 0..1 (measured:
    // (124,249,150) gh=0.04 -> grey 186; gh=0.02 stays colour).
    final grey = applyColorBalanceRgb(
      124 / 255,
      249 / 255,
      150 / 255,
      shadows: const [0, 0, 0],
      midtones: const [0, 0, 0],
      highlights: const [0, 0.04, 0],
      preserveLightness: true,
    );
    h.expectClose(grey[0], 186.5 / 255, 0.01);
    h.expectEq(grey[0], grey[1]);
    h.expectEq(grey[1], grey[2]);
    final colourOut = applyColorBalanceRgb(
      124 / 255,
      249 / 255,
      150 / 255,
      shadows: const [0, 0, 0],
      midtones: const [0, 0, 0],
      highlights: const [0, 0.02, 0],
      preserveLightness: true,
    );
    h.expectTrue(colourOut[1] > colourOut[0] + 0.3, '$colourOut');
    // pl=0 never greys.
    final noPl = applyColorBalanceRgb(
      124 / 255,
      249 / 255,
      150 / 255,
      shadows: const [0, 0, 0],
      midtones: const [0, 0, 0],
      highlights: const [0, 0.5, 0],
      preserveLightness: false,
    );
    h.expectTrue(noPl[1] > 0.99 && noPl[0] < 0.6, '$noPl');
    // Headroom: exposure then temperature must not clamp
    // between stages (blue 196/255, exposure +30, temp +25
    // exports at 255, not 226).
    final graded = applyColourGradeRgb(
      46 / 255,
      66 / 255,
      196 / 255,
      ColourGradeNode(
        adjustment: colour.ColourAdjustment(exposure: 30, temperature: 25),
      ),
      pointOnly: true,
    );
    h.expectClose(graded[2], 1.0, 0.01);
  });

  h.test('slice F: YUV-plane grain per-channel std', () {
    // alls=30: model R/G/B std 17.1/12.7/20.2 (measured
    // export), not 17.3 on every channel.
    final sums = [0.0, 0.0, 0.0];
    final sqs = [0.0, 0.0, 0.0];
    const n = 256;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        final d = grainRgbDelta(x, y, 0, grainAmplitudeFor(50));
        for (var c = 0; c < 3; c++) {
          sums[c] += d[c] * 255;
          sqs[c] += d[c] * 255 * d[c] * 255;
        }
      }
    }
    final stds = [
      for (var c = 0; c < 3; c++)
        math.sqrt(sqs[c] / (n * n) - math.pow(sums[c] / (n * n), 2)),
    ];
    h.expectClose(stds[0], 17.1, 1.2);
    h.expectClose(stds[1], 12.7, 1.2);
    h.expectClose(stds[2], 20.2, 1.2);
  });

  h.test('slice F: polygon/brush masks are shader-carried (baked)', () {
    for (final mask in <colour.Mask>[
      colour.PolygonMask(
        points: const [
          (x: 0.2, y: 0.2),
          (x: 0.8, y: 0.3),
          (x: 0.6, y: 0.8),
        ],
        feather: 0.04,
      ),
      colour.BrushMask(
        strokes: [
          colour.BrushStroke(
            points: const [(x: 0.3, y: 0.5), (x: 0.7, y: 0.5)],
            radius: 0.15,
          ),
        ],
        feather: 0.03,
      ),
    ]) {
      final program = buildGpuPreviewProgram(
        _graph(const []),
        effects: ShaderPreviewEffects(mask: mask),
      );
      h.expectTrue(program.supported, '${program.unsupportedReasons}');
      h.expectTrue(program.maskAlphaBaked != null);
      final baked = program.maskAlphaBaked!;
      // Baked sample tracks exact alpha at centre/edge points.
      for (final (u, v) in [(0.5, 0.5), (0.1, 0.1), (0.9, 0.9), (0.35, 0.45)]) {
        h.expectClose(
          baked.sampleAlpha(u, v),
          mask.evaluateAlpha(u, v),
          0.08,
        );
      }
    }
  });
}
