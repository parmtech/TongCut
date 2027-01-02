/// Preview parity slice 9 app tests: the fixed shader actually
/// renders the baked grade / canvas blur / despill / grain
/// headless (pixel checks, synthetic frames), the whole-frame
/// shader asset matches its Dart source and compiles, and the
/// shaped transition geometry clips as measured.
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/preview/grade_lut_image.dart';
import 'package:tongcut/preview/gpu_preview.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_render/tongcut_render.dart';

RenderGraph _graph(
  List<EffectNode> nodes, {
  RenderCanvas canvas = const RenderCanvas(width: 64, height: 64),
  int sourceWidth = 64,
  int sourceHeight = 64,
}) => RenderGraph(
  source: SourceClip(
    inputPath: 'clip.mp4',
    width: sourceWidth,
    height: sourceHeight,
    duration: const Duration(seconds: 2),
    hasAudio: false,
  ),
  canvas: canvas,
  nodes: nodes,
);

Future<ui.Image> _imageFromRgba(RgbaImage frame) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final paint = Paint();
  for (var y = 0; y < frame.height; y++) {
    for (var x = 0; x < frame.width; x++) {
      final px = frame.pixelAt(x, y);
      paint.color = Color.fromARGB(255, px[0], px[1], px[2]);
      canvas.drawRect(Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1), paint);
    }
  }
  return recorder.endRecording().toImage(frame.width, frame.height);
}

Future<ByteData> _renderShader(
  GpuPreviewProgram program,
  ui.Image source, {
  int width = 64,
  int height = 64,
  ui.Image? backgroundImage,
}) async {
  final fragment = await ui.FragmentProgram.fromAsset(gpuShaderAssetPath);
  final shader = fragment.fragmentShader();
  final floats = program.uniformFloatsForSize(
    targetWidth: width.toDouble(),
    targetHeight: height.toDouble(),
    textureWidth: source.width.toDouble(),
    textureHeight: source.height.toDouble(),
  );
  for (var i = 0; i < floats.length; i++) {
    shader.setFloat(i, floats[i]);
  }
  shader.setImageSampler(0, source);
  shader.setImageSampler(
    1,
    program.preLut == null ? source : await gradeLutImage(program.preLut!),
  );
  shader.setImageSampler(
    2,
    program.postLut == null ? source : await gradeLutImage(program.postLut!),
  );
  shader.setImageSampler(3, backgroundImage ?? source);
  shader.setImageSampler(
    4,
    program.maskAlphaBaked == null
        ? source
        : await maskAlphaImage(program.maskAlphaBaked!),
  );
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..shader = shader,
  );
  final rendered = await recorder.endRecording().toImage(width, height);
  return (await rendered.toByteData(format: ui.ImageByteFormat.rawRgba))!;
}

List<int> _pixel(ByteData bytes, int width, int x, int y) {
  final i = (y * width + x) * 4;
  return [bytes.getUint8(i), bytes.getUint8(i + 1), bytes.getUint8(i + 2)];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('whole-frame shader asset matches Dart source, compiles', () async {
    final asset = File(wholeFrameShaderAssetPath).readAsStringSync();
    expect(asset, wholeFrameShaderSource);
    expect(validateWholeFrameShaderSource(asset), isEmpty);
    final program = await ui.FragmentProgram.fromAsset(
      wholeFrameShaderAssetPath,
    );
    final shader = program.fragmentShader();
    final whole = buildGpuPreviewProgram(
      _graph(const []),
      effects: const ShaderPreviewEffects(rangeBlurSigma: 4),
      wholeFramePost: true,
    ).wholeFrame!;
    final floats = whole.uniformFloatsForSize(
      targetWidth: 64,
      targetHeight: 64,
    );
    expect(floats.length, wholeFrameUniformFloatCount);
    for (var i = 0; i < floats.length; i++) {
      shader.setFloat(i, floats[i]);
    }
    final image = await _imageFromRgba(RgbaImage.solid(64, 64, 90, 90, 90));
    shader.setImageSampler(0, image);
    shader.setImageSampler(1, image);
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
        .drawRect(const Rect.fromLTWH(0, 0, 64, 64), Paint()..shader = shader);
    final rendered = await recorder.endRecording().toImage(64, 64);
    expect(rendered.width, 64);
  });

  test('shader renders baked HSL/curves/wheels grade live', () async {
    final grade = ColourGradeNode(
      adjustment: colour.ColourAdjustment(exposure: 50),
      hsl: colour.HslAdjustments({
        colour.HueBand.red: colour.HslBandAdjustment(saturation: -100),
      }),
      wheels: colour.ColourWheels(lift: colour.ColourWheel(x: 0.8)),
    );
    final program = buildGpuPreviewProgram(_graph([grade]));
    expect(program.supported, isTrue, reason: '${program.unsupportedReasons}');
    final source = await _imageFromRgba(RgbaImage.solid(64, 64, 160, 60, 60));
    final bytes = await _renderShader(program, source);
    final centre = _pixel(bytes, 64, 32, 32);
    final exact = applyColourGradeRgb(
      160 / 255,
      60 / 255,
      60 / 255,
      grade,
      pointOnly: true,
    );
    for (var c = 0; c < 3; c++) {
      expect(
        (centre[c] - exact[c] * 255).abs(),
        lessThan(8),
        reason: 'channel $c shader $centre exact $exact',
      );
    }
    // Desaturated + exposure: channels closer than the source.
    expect((centre[0] - centre[1]).abs(), lessThan(70));
  });

  test('shader renders canvas blur background + green despill', () async {
    final blurProgram = buildGpuPreviewProgram(
      _graph(
        const [],
        sourceWidth: 128,
        sourceHeight: 64,
        canvas: const RenderCanvas(
          width: 64,
          height: 64,
          backgroundKind: CanvasBackgroundKind.blur,
          backgroundBlurSigma: 8,
          backgroundDim: 0.25,
        ),
      ),
    );
    final source = await _imageFromRgba(RgbaImage.solid(128, 64, 200, 40, 40));
    final bytes = await _renderShader(blurProgram, source);
    final top = _pixel(bytes, 64, 32, 2);
    expect(top[0], inInclusiveRange(125, 175), reason: 'blur bg $top');
    final centre = _pixel(bytes, 64, 32, 32);
    expect(centre[0], greaterThan(180), reason: 'clip $centre');

    final despillProgram = buildGpuPreviewProgram(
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
    final mixed = await _imageFromRgba(RgbaImage.solid(64, 64, 100, 200, 100));
    final despillBytes = await _renderShader(despillProgram, mixed);
    final px = _pixel(despillBytes, 64, 32, 32);
    expect(px[1], lessThan(125), reason: 'despilled $px');
  });

  test('shader grain: flat frame gains measured-amplitude noise', () async {
    final program = buildGpuPreviewProgram(
      _graph([ColourGradeNode(adjustment: colour.ColourAdjustment(grain: 50))]),
      timeSeconds: 1,
    );
    final source = await _imageFromRgba(RgbaImage.solid(64, 64, 128, 128, 128));
    final bytes = await _renderShader(program, source);
    var sum = 0.0;
    var sumSq = 0.0;
    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        final d = _pixel(bytes, 64, x, y)[0] - 128;
        sum += d;
        sumSq += d * d;
      }
    }
    final mean = sum / 4096;
    final std = (sumSq / 4096 - mean * mean);
    expect(mean.abs(), lessThan(2), reason: 'grain mean $mean');
    // Uniform +-30: variance 300, std 17.32 (slice A).
    expect(std, inInclusiveRange(140, 560), reason: 'grain variance $std');
  });

  test('shader renders baked polygon mask alpha (slice F)', () async {
    final program = buildGpuPreviewProgram(
      _graph(const []),
      effects: ShaderPreviewEffects(
        mask: colour.PolygonMask(
          points: const [
            (x: 0.25, y: 0.25),
            (x: 0.75, y: 0.25),
            (x: 0.75, y: 0.75),
            (x: 0.25, y: 0.75),
          ],
          feather: 0.02,
        ),
      ),
    );
    expect(program.supported, isTrue, reason: '${program.unsupportedReasons}');
    expect(program.maskAlphaBaked, isNotNull);
    final source = await _imageFromRgba(RgbaImage.solid(64, 64, 200, 40, 40));
    final bytes = await _renderShader(program, source);
    // Inside the polygon: source red; outside: canvas
    // background (default black), mask alpha applied.
    final inside = _pixel(bytes, 64, 32, 32);
    final outside = _pixel(bytes, 64, 4, 4);
    expect(inside[0], greaterThan(150), reason: 'inside $inside');
    expect(outside[0], lessThan(80), reason: 'outside $outside');
  });

  testWidgets('advanced grade widget paints shader, not CPU still', (
    tester,
  ) async {
    final image = await _imageFromRgba(RgbaImage.solid(64, 64, 160, 60, 60));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 200,
            height: 200,
            child: TongCutGpuPreview(
              graph: _graph([
                ColourGradeNode(
                  adjustment: colour.ColourAdjustment(exposure: 40),
                  curves: colour.CurveSet(
                    master: colour.ToneCurve([
                      colour.CurvePoint(0, 0),
                      colour.CurvePoint(0.5, 0.7),
                      colour.CurvePoint(1, 1),
                    ]),
                  ),
                ),
              ]),
              sourceImage: image,
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    expect(find.byKey(const Key('gpu-preview-shader')), findsOneWidget);
    expect(find.byKey(const Key('gpu-preview-cpu-fallback')), findsNothing);
  });

  test('shaped transition clip geometry', () {
    const size = Size(320, 240);
    // Diagonal sweep half: bottom-right in, top-left out.
    final diag = const TransitionDiagonalClipper(
      0.5,
      fromBottomRight: true,
    ).getClip(size);
    expect(diag.contains(const Offset(310, 230)), isTrue);
    expect(diag.contains(const Offset(10, 10)), isFalse);
    // Squeezeh bands: sides in, centre out at p=0.5.
    final bands = const TransitionSideBandsClipper(0.25).getClip(size);
    expect(bands.contains(const Offset(10, 120)), isTrue);
    expect(bands.contains(const Offset(160, 120)), isFalse);
    expect(bands.contains(const Offset(310, 120)), isTrue);
    // Radial quarter: top-right quadrant in, bottom-left out.
    final radial = const TransitionRadialClipper(0.25).getClip(size);
    expect(radial.contains(const Offset(300, 20)), isTrue);
    expect(radial.contains(const Offset(20, 220)), isFalse);
    // Circle crop radius.
    final circle = const TransitionCircleClipper(50).getClip(size);
    expect(circle.contains(const Offset(160, 120)), isTrue);
    expect(circle.contains(const Offset(10, 10)), isFalse);
  });

  testWidgets('circleopen transition preview clips incoming frame', (
    tester,
  ) async {
    // 1x1 red PNG.
    final png = Uint8List.fromList([
      137,
      80,
      78,
      71,
      13,
      10,
      26,
      10,
      0,
      0,
      0,
      13,
      73,
      72,
      68,
      82,
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      1,
      8,
      2,
      0,
      0,
      0,
      144,
      119,
      83,
      222,
      0,
      0,
      0,
      12,
      73,
      68,
      65,
      84,
      8,
      215,
      99,
      248,
      207,
      192,
      0,
      0,
      3,
      1,
      1,
      0,
      24,
      221,
      141,
      176,
      0,
      0,
      0,
      0,
      73,
      69,
      78,
      68,
      174,
      66,
      96,
      130,
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 240,
            child: TransitionBlendPreview(
              frame: png,
              kind: 'fade',
              direction: 'none',
              progress: 0.5,
              xfadeOverride: 'circleopen',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(ShaderMask), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
  });
}
