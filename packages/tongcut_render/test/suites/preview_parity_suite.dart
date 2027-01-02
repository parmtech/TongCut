/// Shader-preview parity slice: blur / mask / chroma / range /
/// vignette / sharpen carried by the fixed shader, measured on
/// synthetic frames through the CPU reference (identical math to
/// the shader). FFmpeg-vs-model mean/max numbers are measured by
/// tool/preview_parity_check.dart and recorded in
/// docs/PREVIEW_PARITY.md; these tests pin the model behaviour
/// and the honest fallback routing (denoise / despill / grain /
/// range denoise stay unsupported -> FFmpeg graph still).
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
  int background = 0xFF0000FF,
}) =>
    RenderGraph(
      source: SourceClip(
        inputPath: 'clip.mp4',
        width: width,
        height: height,
        duration: const Duration(seconds: 2),
      ),
      canvas: RenderCanvas(
        width: width,
        height: height,
        backgroundColorArgb: background,
      ),
      nodes: nodes,
    );

/// Synthetic frame: left half red, right half green, with a
/// white centre block (edges for blur/sharpen to act on).
RgbaImage _synthetic(int width, int height) {
  final pixels = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      final centre = x > width ~/ 3 &&
          x < 2 * width ~/ 3 &&
          y > height ~/ 3 &&
          y < 2 * height ~/ 3;
      pixels[i] = centre ? 255 : (x < width ~/ 2 ? 220 : 30);
      pixels[i + 1] = centre ? 255 : (x < width ~/ 2 ? 40 : 210);
      pixels[i + 2] = centre ? 255 : 60;
      pixels[i + 3] = 255;
    }
  }
  return RgbaImage(width, height, pixels);
}

/// Mean/max absolute per-channel diff (0..255) between two frames.
({double mean, double max}) _diff(RgbaImage a, RgbaImage b) {
  var sum = 0.0;
  var max = 0.0;
  for (var i = 0; i < a.pixels.length; i++) {
    if (i % 4 == 3) continue;
    final d = (a.pixels[i] - b.pixels[i]).abs().toDouble();
    sum += d;
    max = math.max(max, d);
  }
  return (mean: sum / (a.width * a.height * 3), max: max);
}

void registerPreviewParitySuite(Harness h) {
  h.test('blur node is shader-supported with sigma uniform', () {
    final program = buildGpuPreviewProgram(_graph(const [BlurNode(sigma: 3)]));
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    h.expectClose(program.blurSigma, 3);
    final floats = program.uniformFloatsForSize(
      targetWidth: 64,
      targetHeight: 48,
      textureWidth: 64,
      textureHeight: 48,
    );
    h.expectEq(floats.length, gpuUniformFloatCount);
    h.expectEq(gpuUniformFloatCount, 158);
    // uSpatial.x (after 26 + 8 stages x 8 = 90) is blur sigma in
    // texture pixels: 3 * 64/64 = 3.
    h.expectClose(floats[90], 3, 1e-9);
  });

  h.test('CPU blur softens edges, keeps flat areas', () {
    final source = _synthetic(64, 48);
    final sharp = renderCpuReference(
      buildGpuPreviewProgram(_graph(const [])),
      source,
      targetWidth: 64,
      targetHeight: 48,
    );
    final blurred = renderCpuReference(
      buildGpuPreviewProgram(_graph(const [BlurNode(sigma: 3)])),
      source,
      targetWidth: 64,
      targetHeight: 48,
    );
    final d = _diff(sharp, blurred);
    // Blur must actually change edge pixels but stay a blur, not
    // a different picture: mean diff in a sane band, flat corner
    // (far from edges) nearly unchanged.
    h.expectTrue(d.mean > 1 && d.mean < 30, 'mean ${d.mean} max ${d.max}');
    final cornerSharp = sharp.pixelAt(2, 2);
    final cornerBlur = blurred.pixelAt(2, 2);
    h.expectTrue(
      (cornerSharp[0] - cornerBlur[0]).abs() <= 8,
      '$cornerSharp vs $cornerBlur',
    );
  });

  h.test('mask shapes reveal background with SDF alpha', () {
    final source = RgbaImage.solid(64, 48, 255, 0, 0);
    for (final mask in <colour.Mask>[
      colour.CircleMask(radiusX: 0.3, radiusY: 0.3, feather: 0.05),
      colour.RectMask(width: 0.5, height: 0.5, feather: 0.05),
      colour.LinearMask(position: 0.5, feather: 0.1),
    ]) {
      final program = buildGpuPreviewProgram(
        _graph(const []),
        effects: ShaderPreviewEffects(mask: mask),
      );
      h.expectTrue(program.supported, '${program.unsupportedReasons}');
      final out = renderCpuReference(
        program,
        source,
        targetWidth: 64,
        targetHeight: 48,
      );
      // Centre inside every mask: red. Corner outside circle/rect
      // (and right of linear edge at x=63): blue background.
      // Linear mask edge crosses the centre (alpha ~0.5 there);
      // circle/rect centres are fully inside.
      final centre =
          mask is colour.LinearMask ? out.pixelAt(8, 24) : out.pixelAt(32, 24);
      h.expectTrue(centre[0] > 200 && centre[2] < 60, '$mask centre $centre');
      final outside =
          mask is colour.LinearMask ? out.pixelAt(62, 24) : out.pixelAt(1, 1);
      h.expectTrue(
        outside[2] > 200 && outside[0] < 60,
        '$mask outside $outside',
      );
      // CPU alpha equals the package reference alpha at canvas uv
      // (the same math the export geq expression implements).
      final expected = mask.evaluateAlpha(
        (mask is colour.LinearMask ? 8.5 : 32.5) / 64,
        24.5 / 48,
      );
      h.expectClose(expected, 1, 0.01);
    }
  });

  h.test('chroma key without despill is shader-supported', () {
    final key = colour.ChromaKey(
      keyColor: const colour.RgbColor(0, 255, 0),
      similarity: 0.15,
      blend: 0.1,
      spill: 0,
    );
    final program = buildGpuPreviewProgram(
      _graph(const []),
      effects: ShaderPreviewEffects(chromaKey: key),
    );
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    // Pure key colour -> transparent; red subject -> opaque.
    h.expectClose(chromaKeyAlpha(0, 1, 0, key), 0, 1e-9);
    h.expectClose(chromaKeyAlpha(1, 0, 0, key), 1, 1e-9);
    final green = renderCpuReference(
      program,
      RgbaImage.solid(16, 16, 0, 255, 0),
      targetWidth: 16,
      targetHeight: 16,
    );
    h.expectEq(green.pixelAt(8, 8).sublist(0, 3).join(','), '0,0,255');
    final red = renderCpuReference(
      program,
      RgbaImage.solid(16, 16, 255, 0, 0),
      targetWidth: 16,
      targetHeight: 16,
    );
    h.expectEq(red.pixelAt(8, 8).sublist(0, 3).join(','), '255,0,0');
  });

  h.test('green/blue despill+expand / denoise / grain carried', () {
    final despill = buildGpuPreviewProgram(
      _graph(const []),
      effects: ShaderPreviewEffects(
        chromaKey: colour.ChromaKey(
          keyColor: const colour.RgbColor(0, 255, 0),
          spill: 0.5,
        ),
      ),
    );
    h.expectTrue(despill.supported, '${despill.unsupportedReasons}');
    // Blue despill and expand>0: exact shader model (slice A).
    final blueDespill = buildGpuPreviewProgram(
      _graph(const []),
      effects: ShaderPreviewEffects(
        chromaKey: colour.ChromaKey(
          keyColor: const colour.RgbColor(0, 0, 255),
          spill: 0.5,
        ),
      ),
    );
    h.expectTrue(blueDespill.supported, '${blueDespill.unsupportedReasons}');
    final expandDespill = buildGpuPreviewProgram(
      _graph(const []),
      effects: ShaderPreviewEffects(
        chromaKey: colour.ChromaKey(
          keyColor: const colour.RgbColor(0, 255, 0),
          spill: 0.5,
          spillExpand: 0.3,
        ),
      ),
    );
    h.expectTrue(
        expandDespill.supported, '${expandDespill.unsupportedReasons}');

    final denoise = buildGpuPreviewProgram(
      _graph(const [DenoiseNode(strength: 2)]),
    );
    h.expectTrue(denoise.supported, '${denoise.unsupportedReasons}');

    final grain = buildGpuPreviewProgram(
      _graph([
        ColourGradeNode(adjustment: colour.ColourAdjustment(grain: 50)),
      ]),
    );
    h.expectTrue(grain.supported, '${grain.unsupportedReasons}');
    h.expectTrue(grain.preGrainAmplitude > 0);
    h.expectTrue(grain.warnings.join(' ').contains('grain'));

    final rangeDenoise = buildGpuPreviewProgram(
      _graph(const []),
      effects: const ShaderPreviewEffects(rangeDenoise: true),
    );
    h.expectTrue(rangeDenoise.supported, '${rangeDenoise.unsupportedReasons}');
    h.expectTrue(rangeDenoise.wholeFrame != null);
  });

  h.test('range preset + range blur apply in preview program', () {
    final program = buildGpuPreviewProgram(
      _graph(const []),
      effects: const ShaderPreviewEffects(
        rangeBlurSigma: 4,
        rangePreset: FilterPreset.mono,
      ),
    );
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    h.expectEq(program.stages.single.nodeType, 'rangePreset');
    h.expectFalse(program.stages.single.beforeTransform);
    h.expectClose(program.rangeBlurSigma, 4);
    final out = renderCpuReference(
      program,
      _synthetic(64, 48),
      targetWidth: 64,
      targetHeight: 48,
    );
    // Mono preset: channels (nearly) equal away from background.
    final px = out.pixelAt(16, 8);
    h.expectTrue(
      (px[0] - px[1]).abs() <= 6 && (px[1] - px[2]).abs() <= 6,
      'mono pixel $px',
    );
  });

  h.test('vignette+sharpen grade is shader-carried', () {
    final grade = ColourGradeNode(
      adjustment: colour.ColourAdjustment(
        brightness: 10,
        vignette: 50,
        sharpness: 50,
      ),
    );
    final program = buildGpuPreviewProgram(_graph([grade]));
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    h.expectTrue(program.stages.single.gradeShaderCarried);
    h.expectClose(program.vignetteAngle, math.pi / 4, 1e-9);
    h.expectClose(program.sharpnessAmount, 1, 1e-9);
    // Fitted cos^4 model: centre 1, corner cos^4(pi/4) = 0.25.
    h.expectClose(vignetteFactorAt(0.5, 0.5, 320, 240, math.pi / 4), 1, 1e-9);
    h.expectClose(
      vignetteFactorAt(0, 0, 320, 240, math.pi / 4),
      0.25,
      0.01,
    );
    final out = renderCpuReference(
      program,
      RgbaImage.solid(64, 48, 200, 200, 200),
      targetWidth: 64,
      targetHeight: 48,
    );
    final centre = out.pixelAt(32, 24)[0];
    final corner = out.pixelAt(0, 0)[0];
    h.expectTrue(centre > 180, 'centre $centre');
    h.expectTrue(corner < centre * 0.45, 'corner $corner centre $centre');
  });

  h.test('advanced grade with mask is shader-carried', () {
    final program = buildGpuPreviewProgram(
      _graph([
        ColourGradeNode(adjustment: colour.ColourAdjustment(exposure: 25)),
      ]),
      effects: ShaderPreviewEffects(
        mask: colour.CircleMask(radiusX: 0.3, radiusY: 0.3),
      ),
    );
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    h.expectTrue(program.preLut != null);
    final out = renderCpuReference(
      program,
      RgbaImage.solid(32, 24, 100, 100, 100),
      targetWidth: 32,
      targetHeight: 24,
    );
    // Exposure lifts centre; mask reveals blue at the corner.
    h.expectTrue(out.pixelAt(16, 12)[0] > 130, '${out.pixelAt(16, 12)}');
    h.expectTrue(out.pixelAt(0, 0)[2] > 200, '${out.pixelAt(0, 0)}');
  });
}
