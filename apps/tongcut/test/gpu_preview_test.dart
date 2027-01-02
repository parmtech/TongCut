/// I2 GPU shader preview app tests: shader asset matches the Dart
/// source of truth, the fragment program actually loads/compiles
/// headless, and the widget's honest paths (GPU / CPU fallback /
/// unsupported) render as labelled — never an unfiltered clip.
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/preview/gpu_preview.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_render/tongcut_render.dart';

RenderGraph _graph(List<EffectNode> nodes) => RenderGraph(
  source: const SourceClip(
    inputPath: 'clip.mp4',
    width: 64,
    height: 64,
    duration: Duration(seconds: 2),
    hasAudio: false,
  ),
  canvas: const RenderCanvas(width: 64, height: 64),
  nodes: nodes,
);

Future<ui.Image> _solidImage(int r, int g, int b) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 64, 64),
    Paint()..color = Color.fromARGB(255, r, g, b),
  );
  return recorder.endRecording().toImage(64, 64);
}

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: SizedBox(width: 200, height: 200, child: child)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('shader asset file matches Dart source of truth', () {
    // The bundled asset is impellerc-compiled binary, so compare the
    // repo file (cwd is the app package root under flutter test).
    final asset = File(gpuShaderAssetPath).readAsStringSync();
    expect(asset, gpuShaderSource);
    expect(validateShaderSource(asset), isEmpty);
  });

  test('fragment program loads and compiles headless', () async {
    final program = await ui.FragmentProgram.fromAsset(gpuShaderAssetPath);
    final shader = program.fragmentShader();
    final preview = buildGpuPreviewProgram(
      _graph(const [
        FilterPresetNode(preset: FilterPreset.warm, intensity: 0.8),
        TransformNode(scale: 0.9, rotationDegrees: 5, opacity: 0.95),
      ]),
    );
    final floats = preview.uniformFloatsForSize(
      targetWidth: 200,
      targetHeight: 200,
      textureWidth: 64,
      textureHeight: 64,
    );
    expect(floats.length, gpuUniformFloatCount);
    for (var i = 0; i < floats.length; i++) {
      shader.setFloat(i, floats[i]);
    }
    final image = await _solidImage(200, 100, 50);
    shader.setImageSampler(0, image);
    shader.setImageSampler(1, image);
    shader.setImageSampler(2, image);
    shader.setImageSampler(3, image);
    shader.setImageSampler(4, image);
    // Paint it: a uniform-count or sampler mismatch throws here.
    final recorder = ui.PictureRecorder();
    Canvas(
      recorder,
    ).drawRect(const Rect.fromLTWH(0, 0, 200, 200), Paint()..shader = shader);
    final rendered = await recorder.endRecording().toImage(200, 200);
    final bytes = await rendered.toByteData(format: ui.ImageByteFormat.rawRgba);
    expect(bytes, isNotNull);
    // Centre pixel: warm-filtered, slightly transparent over black.
    final centre = (100 * 200 + 100) * 4;
    final r = bytes!.getUint8(centre);
    final g = bytes.getUint8(centre + 1);
    final b = bytes.getUint8(centre + 2);
    expect(r, greaterThan(g), reason: 'warm centre pixel $r,$g,$b');
    expect(g, greaterThan(b), reason: 'warm centre pixel $r,$g,$b');
    expect(r, greaterThan(100), reason: 'centre not black: $r,$g,$b');
  });

  testWidgets('GPU path paints the shader', (tester) async {
    final image = await _solidImage(200, 100, 50);
    await tester.pumpWidget(
      _host(
        TongCutGpuPreview(
          graph: _graph(const [FilterPresetNode(preset: FilterPreset.vivid)]),
          sourceImage: image,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('gpu-preview-shader')), findsOneWidget);
    expect(find.byKey(const Key('gpu-preview-unsupported')), findsNothing);
  });

  testWidgets('CPU fallback is labelled and renders same graph', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        TongCutGpuPreview(
          graph: _graph(const [FilterPresetNode(preset: FilterPreset.mono)]),
          cpuFrame: RgbaImage.solid(64, 64, 255, 0, 0),
          forceCpuFallback: true,
        ),
      ),
    );
    await tester.pump();
    // decodeImageFromPixels completes on the real async loop.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(find.byKey(const Key('gpu-preview-cpu-fallback')), findsOneWidget);
    expect(find.textContaining('CPU preview fallback'), findsOneWidget);
  });

  testWidgets('no source frame shows honest unsupported, not raw clip', (
    tester,
  ) async {
    await tester.pumpWidget(_host(TongCutGpuPreview(graph: _graph(const []))));
    await tester.pump();
    expect(find.byKey(const Key('gpu-preview-unsupported')), findsOneWidget);
    expect(find.textContaining('no decoded source frame'), findsOneWidget);
  });

  testWidgets('blur/mask/chroma graph paints the shader', (tester) async {
    final image = await _solidImage(0, 255, 0);
    await tester.pumpWidget(
      _host(
        TongCutGpuPreview(
          graph: _graph(const [BlurNode(sigma: 3)]),
          sourceImage: image,
          effects: ShaderPreviewEffects(
            mask: colour.CircleMask(radiusX: 0.35, radiusY: 0.35),
            chromaKey: colour.ChromaKey(
              keyColor: const colour.RgbColor(0, 255, 0),
              spill: 0,
            ),
            rangeBlurSigma: 2,
            rangePreset: FilterPreset.warm,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('gpu-preview-shader')), findsOneWidget);
    expect(find.byKey(const Key('gpu-preview-unsupported')), findsNothing);
  });

  testWidgets('green and blue despill paint shader (slice A)', (tester) async {
    final image = await _solidImage(100, 200, 100);
    await tester.pumpWidget(
      _host(
        TongCutGpuPreview(
          graph: _graph(const []),
          sourceImage: image,
          effects: ShaderPreviewEffects(
            chromaKey: colour.ChromaKey(
              keyColor: const colour.RgbColor(0, 255, 0),
              spill: 0.5,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('gpu-preview-shader')), findsOneWidget);
    await tester.pumpWidget(
      _host(
        TongCutGpuPreview(
          graph: _graph(const []),
          sourceImage: image,
          effects: ShaderPreviewEffects(
            chromaKey: colour.ChromaKey(
              keyColor: const colour.RgbColor(0, 0, 255),
              spill: 0.5,
              spillExpand: 0.5,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('gpu-preview-shader')), findsOneWidget);
    expect(find.byKey(const Key('gpu-preview-unsupported')), findsNothing);
  });

  testWidgets('text graph shows unsupported with graph-still reason', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        TongCutGpuPreview(
          graph: _graph(const [TextOverlayNode(text: 'Hello')]),
          cpuFrame: RgbaImage.solid(64, 64, 10, 20, 30),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('gpu-preview-unsupported')), findsOneWidget);
    expect(find.textContaining('FFmpeg graph still'), findsOneWidget);
  });
}
