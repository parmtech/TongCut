/// I2 GPU shader preview suite: program resolution from the export
/// graph, uniform layout, shader-source structure, CPU-reference
/// golden frames, and honest fallback decisions. Headless by design;
/// real GPU/device execution is NOT RUN here.
library;

import 'package:tongcut_render/tongcut_render.dart';

import '../fixtures.dart';
import '../harness.dart';

RenderGraph _graph(
  List<EffectNode> nodes, {
  int canvasWidth = 64,
  int canvasHeight = 64,
  int background = 0xFF000000,
}) =>
    RenderGraph(
      source: const SourceClip(
        inputPath: 'clip.mp4',
        width: 64,
        height: 64,
        duration: Duration(seconds: 2),
      ),
      canvas: RenderCanvas(
        width: canvasWidth,
        height: canvasHeight,
        backgroundColorArgb: background,
      ),
      nodes: nodes,
    );

bool _nearPixel(List<int> pixel, List<int> expected, int tolerance) {
  for (var c = 0; c < 3; c++) {
    if ((pixel[c] - expected[c]).abs() > tolerance) return false;
  }
  return true;
}

void registerShaderSuite(Harness h) {
  h.test('shader source passes structural validation', () {
    h.expectListEq(validateShaderSource(gpuShaderSource), const []);
  });

  h.test('shader source validation catches drift', () {
    final broken = gpuShaderSource.replaceAll(
      'uniform vec4 uStage3A;',
      'uniform vec4 uTex0StageThreeA;',
    );
    h.expectTrue(
      validateShaderSource(broken).any((p) => p.contains('uStage3A')),
    );
    final reordered = gpuShaderSource.replaceAll(
      'uniform vec2 uSize;\nuniform vec2 uTextureSize;',
      'uniform vec2 uTextureSize;\nuniform vec2 uSize;',
    );
    h.expectTrue(
      validateShaderSource(reordered).any((p) => p.contains('order')),
    );
  });

  h.test('program hash equals export compile hash (same graph)', () {
    final graph = _graph(const [
      CropNode(left: 0.1, top: 0.1, width: 0.8, height: 0.8),
      FilterPresetNode(preset: FilterPreset.warm, intensity: 0.7),
      TransformNode(scale: 0.9, rotationDegrees: 10, opacity: 0.9),
      ColourEqNode(brightness: 0.02),
    ]);
    final program = buildGpuPreviewProgram(graph);
    final compiled = compileGraph(graph, RenderTarget.fromCanvas(graph.canvas));
    h.expectEq(program.graphHash, compiled.graphHash);
    h.expectEq(program.graphHash, graph.graphHash);
    h.expectTrue(program.supported, program.unsupportedReasons.join(';'));
    h.expectEq(program.stages.length, 2);
    h.expectEq(program.preStageCount, 1);
    h.expectFalse(program.stages[1].beforeTransform);
  });

  h.test('preset stage resolves to the same params export compiles', () {
    final preset = buildGpuPreviewProgram(
      _graph(const [
        FilterPresetNode(preset: FilterPreset.vivid, intensity: 0.5),
      ]),
    );
    final manual = FilterPreset.vivid.params.scaledBy(0.5);
    final params = preset.stages.single.params;
    h.expectClose(params.brightness, manual.brightness);
    h.expectClose(params.contrast, manual.contrast);
    h.expectClose(params.saturation, manual.saturation);
    h.expectClose(params.hueDegrees, manual.hueDegrees);
  });

  h.test('uniform floats: count, layout, geometry, stage flags', () {
    final program = buildGpuPreviewProgram(
      _graph(
        const [
          CropNode(left: 0.25, top: 0, width: 0.5, height: 1),
          ColourEqNode(saturation: 0),
          TransformNode(scale: 0.5, rotationDegrees: 90, opacity: 0.5),
        ],
        background: 0xFF102030,
      ),
    );
    final floats = program.uniformFloatsForSize(
      targetWidth: 100,
      targetHeight: 100,
      textureWidth: 64,
      textureHeight: 64,
    );
    h.expectEq(floats.length, gpuUniformFloatCount);
    h.expectEq(gpuUniformFloatCount, 158);
    // uSize, uTextureSize
    h.expectListEq(floats.sublist(0, 4), [100.0, 100.0, 64.0, 64.0]);
    // uBackground rgb from 0x102030
    h.expectClose(floats[4], 0x10 / 255);
    h.expectClose(floats[5], 0x20 / 255);
    h.expectClose(floats[6], 0x30 / 255);
    // uCrop
    h.expectListEq(floats.sublist(8, 12), [0.25, 0.0, 0.5, 1.0]);
    // Cropped frame is 32x64 (aspect 0.5); fit in 100x100 is
    // 50x100, scale 0.5 -> display 25x50. Rotation 90: cos~0, sin=1.
    h.expectClose(floats[12], 25);
    h.expectClose(floats[13], 50);
    h.expectClose(floats[14], 0, 1e-9);
    h.expectClose(floats[15], 1);
    // uControl: opacity, preStages, totalStages
    h.expectListEq(floats.sublist(16, 19), [0.5, 1.0, 1.0]);
    // uOffset: centred without a motion transform.
    h.expectListEq(floats.sublist(20, 22), [0.0, 0.0]);
    // Stage 0: saturation 0 only -> luma off, chroma on, hue off.
    h.expectListEq(
      floats.sublist(26, 34),
      [0.0, 1.0, 0.0, 0.0, 1.0, 0.0, 1.0, 0.0],
    );
    // Stage 1 (unused): identity, all enables off.
    h.expectListEq(
      floats.sublist(34, 42),
      [0.0, 1.0, 1.0, 0.0, 1.0, 0.0, 0.0, 0.0],
    );
  });

  h.test('uniform floats reject non-positive sizes', () {
    final program = buildGpuPreviewProgram(_graph(const []));
    h.expectThrows<ArgumentError>(
      () => program.uniformFloatsForSize(
        targetWidth: 0,
        targetHeight: 10,
        textureWidth: 10,
        textureHeight: 10,
      ),
    );
  });

  h.test('text graph is unsupported with reason, never dropped', () {
    final program = buildGpuPreviewProgram(fullGraph());
    h.expectFalse(program.supported);
    h.expectTrue(
      program.unsupportedReasons.any((r) => r.contains('text overlay')),
      program.unsupportedReasons.join(';'),
    );
    h.expectThrows<StateError>(
      () => renderCpuReference(
        program,
        RgbaImage.solid(8, 8, 10, 20, 30),
        targetWidth: 8,
        targetHeight: 8,
      ),
      'text overlay',
    );
  });

  h.test('more than 8 colour stages bake into the group LUT', () {
    final program = buildGpuPreviewProgram(
      _graph([
        for (var i = 0; i < maxGpuColourStages + 1; i++)
          const ColourEqNode(brightness: 0.01),
      ]),
    );
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    h.expectTrue(program.preLut != null);
    final atCapacity = buildGpuPreviewProgram(
      _graph([
        for (var i = 0; i < maxGpuColourStages; i++)
          const ColourEqNode(brightness: 0.01),
      ]),
    );
    h.expectTrue(atCapacity.supported);
  });

  h.test('crop after transform is unsupported; before is supported', () {
    final after = buildGpuPreviewProgram(
      _graph(const [
        TransformNode(scale: 0.8),
        CropNode(left: 0.1, top: 0.1, width: 0.8, height: 0.8),
      ]),
    );
    h.expectFalse(after.supported);
    final before = buildGpuPreviewProgram(
      _graph(const [
        CropNode(left: 0.1, top: 0.1, width: 0.8, height: 0.8),
        TransformNode(scale: 0.8),
      ]),
    );
    h.expectTrue(before.supported);
  });

  h.test('invalid graph throws like export compilation', () {
    h.expectThrows<RenderValidationException>(
      () => buildGpuPreviewProgram(
        _graph(const [ColourEqNode(brightness: 5)]),
      ),
    );
  });

  h.test('audio node warns, does not block picture preview', () {
    final program = buildGpuPreviewProgram(
      _graph(const [AudioNode(volume: 0.5)]),
    );
    h.expectTrue(program.supported);
    h.expectTrue(program.warnings.any((w) => w.contains('audio node')));
  });

  h.test('fallback decisions are honest and never raw-clip', () {
    final supported = buildGpuPreviewProgram(_graph(const []));
    h.expectEq(
      decideGpuFallback(
        program: supported,
        shaderLoaded: true,
        hasSourceFrame: true,
      ).path,
      GpuPreviewPath.gpuShader,
    );
    h.expectEq(
      decideGpuFallback(
        program: supported,
        shaderLoaded: false,
        hasSourceFrame: true,
      ).path,
      GpuPreviewPath.cpuReference,
    );
    h.expectEq(
      decideGpuFallback(
        program: supported,
        shaderLoaded: false,
        hasSourceFrame: true,
        cpuFallbackAvailable: false,
      ).path,
      GpuPreviewPath.unsupported,
    );
    h.expectEq(
      decideGpuFallback(
        program: supported,
        shaderLoaded: true,
        hasSourceFrame: false,
      ).path,
      GpuPreviewPath.unsupported,
    );
    final textProgram = buildGpuPreviewProgram(fullGraph());
    final decision = decideGpuFallback(
      program: textProgram,
      shaderLoaded: true,
      hasSourceFrame: true,
    );
    h.expectEq(decision.path, GpuPreviewPath.unsupported);
    h.expectTrue(decision.reason.contains('FFmpeg graph still'));
    h.expectTrue(decision.reason.contains('never shown'));
  });

  h.test('colour stage math: identity is exact', () {
    final out = applyColourStageRgb(0.2, 0.5, 0.9, const ColourParams());
    h.expectClose(out[0], 0.2, 1e-9);
    h.expectClose(out[1], 0.5, 1e-9);
    h.expectClose(out[2], 0.9, 1e-9);
  });

  h.test('colour stage math: mono saturation removes colour', () {
    final out = applyColourStageRgb(
      1,
      0,
      0,
      const ColourParams(saturation: 0),
    );
    // Pure red luma is 0.299; hue s=0 centres chroma at 128, so
    // the grey is the BT.601 luma (J1 LGPL chain).
    h.expectClose(out[0], out[1], 0.02);
    h.expectClose(out[1], out[2], 0.02);
    h.expectClose(out[0], 0.299, 0.01);
  });

  h.test('colour stage math: hue 90 rotates red toward green', () {
    // Measured FFmpeg hue=h=90 on red YUV (81,90,240) -> (81,16,90),
    // which is green-dominant in RGB with red nearly gone.
    final out = applyColourStageRgb(
      1,
      0,
      0,
      const ColourParams(hueDegrees: 90),
    );
    h.expectTrue(
      out[1] > out[0] && out[1] > out[2],
      'green should dominate, got $out',
    );
    h.expectTrue(out[0] < 0.2, 'red should fall, got $out');
  });

  h.test('CPU golden: identity graph reproduces source pixels', () {
    final source = RgbaImage.solid(16, 16, 200, 30, 60);
    final program = buildGpuPreviewProgram(_graph(const []));
    final frame = renderCpuReference(
      program,
      source,
      targetWidth: 16,
      targetHeight: 16,
    );
    h.expectTrue(_nearPixel(frame.pixelAt(8, 8), [200, 30, 60], 1));
    h.expectTrue(_nearPixel(frame.pixelAt(0, 0), [200, 30, 60], 1));
  });

  h.test('CPU golden: crop selects the cropped region only', () {
    // Left half red, right half blue; crop right half -> all blue.
    final pixels = RgbaImage.solid(16, 16, 255, 0, 0);
    for (var y = 0; y < 16; y++) {
      for (var x = 8; x < 16; x++) {
        final i = (y * 16 + x) * 4;
        pixels.pixels[i] = 0;
        pixels.pixels[i + 2] = 255;
      }
    }
    final program = buildGpuPreviewProgram(
      _graph(const [CropNode(left: 0.5, top: 0, width: 0.5, height: 1)]),
    );
    final frame = renderCpuReference(
      program,
      pixels,
      targetWidth: 16,
      targetHeight: 32,
    );
    h.expectTrue(
      _nearPixel(frame.pixelAt(8, 16), [0, 0, 255], 2),
      'got ${frame.pixelAt(8, 16)}',
    );
  });

  h.test('CPU golden: transform scale+opacity composites over bg', () {
    final source = RgbaImage.solid(16, 16, 255, 255, 255);
    final program = buildGpuPreviewProgram(
      _graph(
        const [TransformNode(scale: 0.5, opacity: 0.5)],
        background: 0xFF000000,
      ),
    );
    final frame = renderCpuReference(
      program,
      source,
      targetWidth: 16,
      targetHeight: 16,
    );
    // Centre: white at 50% over black = 128 grey. Corner: background.
    h.expectTrue(_nearPixel(frame.pixelAt(8, 8), [128, 128, 128], 2));
    h.expectTrue(_nearPixel(frame.pixelAt(0, 0), [0, 0, 0], 1));
  });

  h.test('CPU golden: rotation 90 clockwise moves right dot to bottom', () {
    // White dot right of centre on black; FFmpeg rotate=+90deg is
    // clockwise (measured), so the dot must end below centre.
    final source = RgbaImage.solid(32, 32, 0, 0, 0);
    for (var y = 14; y < 18; y++) {
      for (var x = 24; x < 28; x++) {
        final i = (y * 32 + x) * 4;
        source.pixels[i] = 255;
        source.pixels[i + 1] = 255;
        source.pixels[i + 2] = 255;
      }
    }
    final program = buildGpuPreviewProgram(
      _graph(const [TransformNode(rotationDegrees: 90)]),
    );
    final frame = renderCpuReference(
      program,
      source,
      targetWidth: 32,
      targetHeight: 32,
    );
    h.expectTrue(
      frame.pixelAt(16, 26)[0] > 200,
      'bottom dot, got ${frame.pixelAt(16, 26)}',
    );
    h.expectTrue(
      frame.pixelAt(16, 6)[0] < 55,
      'top empty, got ${frame.pixelAt(16, 6)}',
    );
    h.expectTrue(frame.pixelAt(26, 16)[0] < 55, 'right now empty');
  });

  h.test('CPU golden: colour after transform recolours background', () {
    final source = RgbaImage.solid(16, 16, 128, 128, 128);
    final afterProgram = buildGpuPreviewProgram(
      _graph(
        const [
          TransformNode(scale: 0.5),
          ColourEqNode(brightness: 0.2),
        ],
        background: 0xFF000000,
      ),
    );
    final after = renderCpuReference(
      afterProgram,
      source,
      targetWidth: 16,
      targetHeight: 16,
    );
    // Background corner brightened by post-transform stage.
    h.expectTrue(
      after.pixelAt(0, 0)[0] > 30,
      'bg recoloured, got ${after.pixelAt(0, 0)}',
    );

    final beforeProgram = buildGpuPreviewProgram(
      _graph(
        const [
          ColourEqNode(brightness: 0.2),
          TransformNode(scale: 0.5),
        ],
        background: 0xFF000000,
      ),
    );
    final before = renderCpuReference(
      beforeProgram,
      source,
      targetWidth: 16,
      targetHeight: 16,
    );
    // Background corner untouched when colour is pre-transform.
    h.expectTrue(_nearPixel(before.pixelAt(0, 0), [0, 0, 0], 1));
    // Clip centre brightened in both cases.
    h.expectTrue(before.pixelAt(8, 8)[0] > 150);
    h.expectTrue(after.pixelAt(8, 8)[0] > 150);
  });

  h.test('CPU golden: mono preset frame is greyscale', () {
    final source = RgbaImage.solid(16, 16, 255, 0, 0);
    final program = buildGpuPreviewProgram(
      _graph(const [FilterPresetNode(preset: FilterPreset.mono)]),
    );
    final frame = renderCpuReference(
      program,
      source,
      targetWidth: 16,
      targetHeight: 16,
    );
    final pixel = frame.pixelAt(8, 8);
    h.expectTrue((pixel[0] - pixel[1]).abs() <= 3, 'got $pixel');
    h.expectTrue((pixel[1] - pixel[2]).abs() <= 3, 'got $pixel');
  });

  h.test('CPU reference rejects bad sizes and bad images', () {
    final program = buildGpuPreviewProgram(_graph(const []));
    h.expectThrows<ArgumentError>(
      () => renderCpuReference(
        program,
        RgbaImage.solid(4, 4, 0, 0, 0),
        targetWidth: 0,
        targetHeight: 4,
      ),
    );
    h.expectThrows<ArgumentError>(() => RgbaImage.solid(0, 4, 0, 0, 0));
  });

  h.test('blur and denoise (cross-patch NLM model) are shader-carried', () {
    final blur = buildGpuPreviewProgram(_graph(const [BlurNode(sigma: 2)]));
    h.expectTrue(blur.supported, '${blur.unsupportedReasons}');
    h.expectClose(blur.blurSigma, 2);
    final denoise = buildGpuPreviewProgram(
      _graph(const [DenoiseNode(strength: 2)]),
    );
    h.expectTrue(denoise.supported, '${denoise.unsupportedReasons}');
    h.expectClose(denoise.denoiseStrength, 2);
    h.expectTrue(
      denoise.warnings.any((r) => r.contains('cross-patch')),
      denoise.warnings.join(';'),
    );
    // Identity blur/denoise stays supported (compiler emits nothing).
    final identity = buildGpuPreviewProgram(
      _graph(const [BlurNode(), DenoiseNode()]),
    );
    h.expectTrue(identity.supported);
  });

  h.test('J1: brightness+contrast stage math matches LGPL chain', () {
    // Grey 0.5 + brightness 0.1 = 0.6; contrast 1.5 around 0.5:
    // 0.5 + 0.1 * 1.5 = 0.65 on every channel.
    final out = applyColourStageRgb(
      0.5,
      0.5,
      0.5,
      const ColourParams(brightness: 0.1, contrast: 1.5),
    );
    h.expectClose(out[0], 0.65, 1e-9);
    h.expectClose(out[1], 0.65, 1e-9);
    h.expectClose(out[2], 0.65, 1e-9);
  });
}
