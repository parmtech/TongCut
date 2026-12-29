import 'dart:typed_data';

import 'package:tongcut_render/tongcut_render.dart';

import '../harness.dart';

RenderGraph _graph(RenderCanvas canvas, {List<EffectNode> nodes = const []}) =>
    RenderGraph(
      source: const SourceClip(
        inputPath: 'clip.mp4',
        width: 320,
        height: 240,
        duration: Duration(seconds: 2),
        hasAudio: false,
      ),
      canvas: canvas,
      nodes: nodes,
    );

void registerCanvasSuite(Harness h) {
  h.test('canvas identity compiles without a canvas stage', () {
    final compiled = compileGraph(
      _graph(const RenderCanvas(width: 320, height: 240)),
      const RenderTarget(320, 240),
    );
    h.expectFalse(compiled.filterComplex.contains('canvasfg'));
    h.expectFalse(compiled.filterComplex.contains('drawbox'));
  });

  h.test('canvas crop/flip/quarter/fine/zoom/pan compile in order', () {
    final compiled = compileGraph(
      _graph(
        const RenderCanvas(
          width: 240,
          height: 320,
          cropLeft: 0.25,
          flipHorizontal: true,
          rotationQuarterTurns: 1,
          rotationDegrees: 10,
          zoom: 1.2,
          panX: 0.1,
        ),
      ),
      const RenderTarget(240, 320),
    );
    final f = compiled.filterComplex;
    h.expectTrue(f.contains('crop=240:240:80:0'), f);
    h.expectTrue(f.indexOf('crop=') < f.indexOf('hflip'), f);
    h.expectTrue(f.indexOf('hflip') < f.indexOf('transpose=1'), f);
    h.expectTrue(f.indexOf('transpose=1') < f.indexOf('rotate='), f);
    h.expectTrue(f.contains('overlay=x='), f);
    h.expectTrue(f.contains('[canvasbg][canvasfg]overlay'), f);
  });

  h.test('canvas blur background splits the same frame', () {
    final compiled = compileGraph(
      _graph(
        const RenderCanvas(
          width: 320,
          height: 320,
          backgroundKind: CanvasBackgroundKind.blur,
          backgroundBlurSigma: 20,
          backgroundDim: 0.5,
          zoom: 0.5,
        ),
      ),
      const RenderTarget(320, 320),
    );
    final f = compiled.filterComplex;
    h.expectTrue(f.contains('split[canvasfgin][canvasbgin]'), f);
    h.expectTrue(f.contains('gblur=sigma=20'), f);
    h.expectTrue(f.contains('colorchannelmixer=rr=0.5'), f);
  });

  h.test('canvas image background emits the caller pad + warning', () {
    final graph = _graph(
      const RenderCanvas(
        width: 320,
        height: 320,
        backgroundKind: CanvasBackgroundKind.image,
        backgroundImagePath: '/media/bg.png',
        zoom: 0.5,
      ),
    );
    final compiled = compileGraph(graph, const RenderTarget(320, 320));
    h.expectTrue(compiled.filterComplex.contains('[canvasbg][canvasfg]'));
    h.expectTrue(
      compiled.warnings.any((w) => w.message.contains('[canvasbg]')),
    );
    final bgFilter = canvasImageBackgroundFilter(
      graph.canvas,
      const RenderTarget(320, 320),
    );
    h.expectTrue(bgFilter.contains('force_original_aspect_ratio=increase'));
    h.expectTrue(bgFilter.contains('crop=320:320'));
  });

  h.test('canvas frame drawbox solid + double', () {
    final solid = canvasFrameFilters(
      const RenderCanvas(
        width: 320,
        height: 240,
        frameStyle: CanvasFrameStyle.solid,
        frameWidthFraction: 0.05,
        frameColorArgb: 0xFFFFFFFF,
      ),
      const RenderTarget(320, 240),
    );
    h.expectEq(solid.length, 1);
    h.expectTrue(solid.single.contains('drawbox=x=0:y=0:w=320:h=240'));
    h.expectTrue(solid.single.contains(':t=12'));
    final dbl = canvasFrameFilters(
      const RenderCanvas(
        width: 320,
        height: 240,
        frameStyle: CanvasFrameStyle.double,
        frameWidthFraction: 0.05,
      ),
      const RenderTarget(320, 240),
    );
    h.expectEq(dbl.length, 2);
    final compiled = compileGraph(
      _graph(
        const RenderCanvas(
          width: 320,
          height: 240,
          frameStyle: CanvasFrameStyle.solid,
          frameWidthFraction: 0.05,
        ),
      ),
      const RenderTarget(320, 240),
    );
    h.expectTrue(compiled.filterComplex.contains('drawbox='));
  });

  h.test('canvas validation collects bad depth values', () {
    final report = validateGraph(
      _graph(
        const RenderCanvas(
          width: 320,
          height: 240,
          cropLeft: 0.8,
          cropRight: 0.8,
          zoom: 99,
          backgroundKind: CanvasBackgroundKind.image,
        ),
      ),
    );
    h.expectFalse(report.isValid);
    h.expectTrue(report.errors.length >= 3, '$report');
  });

  h.test('canvas JSON round-trip + old JSON defaults', () {
    const canvas = RenderCanvas(
      width: 240,
      height: 320,
      cropTop: 0.1,
      rotationQuarterTurns: 3,
      flipVertical: true,
      backgroundKind: CanvasBackgroundKind.blur,
      frameStyle: CanvasFrameStyle.solid,
      frameWidthFraction: 0.03,
    );
    final restored = RenderCanvas.fromJson(canvas.toJson());
    h.expectEq(restored.cropTop, 0.1);
    h.expectEq(restored.rotationQuarterTurns, 3);
    h.expectEq(restored.backgroundKind, CanvasBackgroundKind.blur);
    h.expectEq(restored.frameStyle, CanvasFrameStyle.solid);
    final old = RenderCanvas.fromJson({'width': 320, 'height': 240});
    h.expectTrue(old.isPlain);
  });

  h.test('shader program maps canvas geometry; blur bg carried', () {
    final program = buildGpuPreviewProgram(
      _graph(
        const RenderCanvas(
          width: 240,
          height: 320,
          cropLeft: 0.25,
          flipHorizontal: true,
          rotationQuarterTurns: 1,
          zoom: 1.2,
          panY: 0.1,
          frameStyle: CanvasFrameStyle.solid,
          frameWidthFraction: 0.02,
        ),
      ),
    );
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    h.expectClose(program.cropLeft, 0.25);
    h.expectClose(program.cropWidth, 0.75);
    h.expectTrue(program.flipHorizontal);
    h.expectClose(program.rotationDegrees, 90);
    h.expectClose(program.offsetY, 0.1);
    h.expectClose(program.scale, 1.2);
    final blur = buildGpuPreviewProgram(
      _graph(
        const RenderCanvas(
          width: 320,
          height: 320,
          backgroundKind: CanvasBackgroundKind.blur,
        ),
      ),
    );
    h.expectTrue(blur.supported, '${blur.unsupportedReasons}');
    h.expectEq(blur.canvasBackgroundKind, CanvasBackgroundKind.blur);
    // Image background without the supplied image refuses.
    final image = buildGpuPreviewProgram(
      _graph(
        const RenderCanvas(
          width: 320,
          height: 320,
          backgroundKind: CanvasBackgroundKind.image,
          backgroundImagePath: '/bg.jpg',
        ),
      ),
    );
    h.expectFalse(image.supported);
    final imageSupplied = buildGpuPreviewProgram(
      _graph(
        const RenderCanvas(
          width: 320,
          height: 320,
          backgroundKind: CanvasBackgroundKind.image,
          backgroundImagePath: '/bg.jpg',
        ),
      ),
      backgroundImageWidth: 100,
      backgroundImageHeight: 50,
    );
    h.expectTrue(
        imageSupplied.supported, '${imageSupplied.unsupportedReasons}');
  });

  h.test('CPU reference honours flip + frame pixels', () {
    // 4x2 source: left red, right green.
    final pixels = <int>[];
    for (var y = 0; y < 2; y++) {
      for (var x = 0; x < 4; x++) {
        pixels.addAll(x < 2 ? [255, 0, 0, 255] : [0, 255, 0, 255]);
      }
    }
    final source = RgbaImage(4, 2, Uint8List.fromList(pixels));
    final flipped = buildGpuPreviewProgram(
      _graph(
        const RenderCanvas(
          width: 40,
          height: 30,
          flipHorizontal: true,
          frameStyle: CanvasFrameStyle.solid,
          frameWidthFraction: 0.1,
          frameColorArgb: 0xFFFFFFFF,
        ),
      ),
    );
    final out = renderCpuReference(
      flipped,
      source,
      targetWidth: 40,
      targetHeight: 30,
    );
    // Corner is frame white; just inside left is flipped green.
    h.expectEq(out.pixelAt(0, 0).sublist(0, 3).join(','), '255,255,255');
    final left = out.pixelAt(6, 15);
    h.expectTrue(left[1] > 200 && left[0] < 60, '$left');
    final right = out.pixelAt(33, 15);
    h.expectTrue(right[0] > 200 && right[1] < 60, '$right');
  });

  h.test('preview descriptor = export graph for canvas depth', () {
    final graph = _graph(
      const RenderCanvas(
        width: 240,
        height: 320,
        cropLeft: 0.1,
        rotationDegrees: 8,
        backgroundKind: CanvasBackgroundKind.blur,
        frameStyle: CanvasFrameStyle.double,
        frameWidthFraction: 0.02,
      ),
    );
    final preview = buildPreviewDescriptor(graph, proxyScale: 0.5);
    final export = compileGraph(graph, const RenderTarget(240, 320));
    h.expectEq(preview.graphHash, export.graphHash);
    h.expectEq(
      preview.compiled.filterSequence.join(','),
      export.filterSequence.join(','),
    );
  });
}
