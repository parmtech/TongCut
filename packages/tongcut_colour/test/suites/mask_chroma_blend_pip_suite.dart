import 'package:tongcut_colour/tongcut_colour.dart';

import '../harness.dart';

void runMaskChromaBlendPipSuite(Harness h) {
  h.test('linear mask alpha: inside, edge, outside, feather, invert', () {
    final mask = LinearMask(angleDegrees: 0, position: 0.5, feather: 0.2);
    h.expectClose(mask.evaluateAlpha(0.1, 0.5), 1, 1e-9);
    h.expectClose(mask.evaluateAlpha(0.5, 0.5), 0.5, 1e-9);
    h.expectClose(mask.evaluateAlpha(0.9, 0.5), 0, 1e-9);
    // Feather ramp is smoothstep: quarter into the ramp < linear 0.25.
    final quarter = mask.evaluateAlpha(0.55, 0.5);
    h.expectTrue(quarter < 0.25 && quarter > 0, 'got $quarter');
    final inverted = LinearMask(
      angleDegrees: 0,
      position: 0.5,
      feather: 0.2,
      invert: true,
    );
    h.expectClose(inverted.evaluateAlpha(0.1, 0.5), 0, 1e-9);
    h.expectClose(inverted.evaluateAlpha(0.9, 0.5), 1, 1e-9);
    // 90 degrees fades top-to-bottom.
    final vertical = LinearMask(angleDegrees: 90, position: 0.5, feather: 0);
    h.expectClose(vertical.evaluateAlpha(0.5, 0.1), 1, 1e-9);
    h.expectClose(vertical.evaluateAlpha(0.5, 0.9), 0, 1e-9);
  });

  h.test('circle mask alpha and ellipse distance', () {
    final mask = CircleMask(radiusX: 0.25, radiusY: 0.25, feather: 0);
    h.expectClose(mask.evaluateAlpha(0.5, 0.5), 1, 1e-9);
    h.expectClose(mask.evaluateAlpha(0.74, 0.5), 1, 1e-9);
    h.expectClose(mask.evaluateAlpha(0.76, 0.5), 0, 1e-9);
    h.expectClose(mask.evaluateAlpha(0, 0), 0, 1e-9);
    final feathered = CircleMask(radiusX: 0.25, radiusY: 0.25, feather: 0.1);
    h.expectClose(feathered.evaluateAlpha(0.75, 0.5), 0.5, 1e-9);
  });

  h.test('rect mask rounded corners cut alpha', () {
    final sharp = RectMask(width: 0.5, height: 0.5, feather: 0);
    h.expectClose(sharp.evaluateAlpha(0.26, 0.26), 1, 1e-9);
    final rounded = RectMask(
      width: 0.5,
      height: 0.5,
      cornerRadius: 0.2,
      feather: 0,
    );
    h.expectClose(rounded.evaluateAlpha(0.26, 0.26), 0, 1e-9);
    h.expectClose(rounded.evaluateAlpha(0.5, 0.5), 1, 1e-9);
    h.expectThrows<ArgumentError>(
      () => RectMask(width: 0.2, height: 0.5, cornerRadius: 0.2),
      'cornerRadius',
    );
  });

  h.test('mask geq expressions carry smoothstep and pixel centres', () {
    final linear = LinearMask(feather: 0.2).toFfmpegGeqFilter();
    h.expectTrue(linear.startsWith('format=rgba,geq='));
    h.expectTrue(linear.contains('(X+0.5)/W'));
    h.expectTrue(linear.contains('clip(0.5-'));
    h.expectTrue(linear.contains('ld(0)*ld(0)*(3-2*ld(0))'));
    h.expectTrue(linear.contains('alpha(X,Y)*'));
    final hard = CircleMask(feather: 0).toFfmpegGeqFilter();
    h.expectTrue(hard.contains('if(lte('));
    h.expectTrue(hard.contains('sqrt(pow('));
    final rect = RectMask(cornerRadius: 0.1, invert: true)
        .toFfmpegGeqFilter(includeFormat: false);
    h.expectTrue(rect.startsWith('geq='));
    h.expectTrue(rect.contains('(1-('));
  });

  h.test('mask json round trip all shapes', () {
    for (final mask in <Mask>[
      LinearMask(angleDegrees: 45, position: 0.3, feather: 0.15),
      CircleMask(radiusX: 0.3, radiusY: 0.2, rotationDegrees: 30),
      RectMask(width: 0.6, height: 0.4, cornerRadius: 0.05, invert: true),
    ]) {
      h.expectEq(Mask.fromJson(mask.toJson()), mask);
    }
    h.expectThrows<FormatException>(
      () => Mask.fromJson({'type': 'star'}),
    );
  });

  h.test('chromakey green auto despill chain', () {
    final key = ChromaKey(
      keyColor: RgbColor.fromHex('#00FF00'),
      similarity: 0.15,
      blend: 0.05,
      spill: 0.6,
    );
    h.expectListEq(key.toFfmpegFilters(), [
      'format=yuva420p',
      'chromakey=color=0x00ff00:similarity=0.15:blend=0.05',
      'despill=type=green:mix=0.6:expand=0',
    ]);
  });

  h.test('chromakey blue screen, spill off, explicit type', () {
    final blue = ChromaKey(keyColor: const RgbColor(0, 0, 255), spill: 0.5);
    h.expectEq(blue.resolvedSpillType, SpillType.blue);
    h.expectTrue(blue.toFilterChain().contains('despill=type=blue'));
    final noSpill = ChromaKey(
      keyColor: const RgbColor(0, 255, 0),
      spill: 0,
    );
    h.expectEq(noSpill.toFfmpegFilters().length, 2);
    final explicit = ChromaKey(
      keyColor: const RgbColor(255, 0, 0),
      spill: 0.5,
      spillType: SpillType.green,
    );
    h.expectTrue(explicit.toFilterChain().contains('despill=type=green'));
  });

  h.test('chromakey spill with non-green/blue key fails honestly', () {
    final red = ChromaKey(keyColor: const RgbColor(255, 0, 0), spill: 0.5);
    h.expectEq(red.resolvedSpillType, null);
    h.expectThrows<StateError>(red.toFfmpegFilters, 'neither');
    h.expectThrows<ArgumentError>(
      () => ChromaKey(keyColor: const RgbColor(0, 255, 0), similarity: 0),
    );
  });

  h.test('chromakey json round trip', () {
    final key = ChromaKey(
      keyColor: const RgbColor(10, 200, 30),
      similarity: 0.2,
      spillExpand: 0.1,
    );
    h.expectEq(ChromaKey.fromJson(key.toJson()), key);
    h.expectThrows<FormatException>(
      () => RgbColor.fromHex('green'),
    );
  });

  h.test('blend modes list maps to ffmpeg names', () {
    h.expectEq(BlendMode.values.length, 30);
    h.expectEq(
      blendModeFfmpegFilter(BlendMode.multiply, opacity: 0.8),
      'blend=c0_mode=multiply:c1_mode=multiply:c2_mode=multiply'
      ':c3_mode=normal:all_opacity=0.8',
    );
    h.expectEq(BlendMode.softLight.ffmpegName, 'softlight');
    h.expectEq(BlendMode.grainMerge.ffmpegName, 'grainmerge');
    for (final mode in BlendMode.values) {
      if (mode.isSupportedByFfmpeg) {
        h.expectTrue(
          blendModeFfmpegFilter(mode).contains('c0_mode='),
          mode.name,
        );
      }
    }
  });

  h.test('HSL blend modes unsupported honestly', () {
    for (final mode in [
      BlendMode.hue,
      BlendMode.saturation,
      BlendMode.colour,
      BlendMode.luminosity,
    ]) {
      h.expectFalse(mode.isSupportedByFfmpeg);
      h.expectThrows<UnsupportedError>(
        () => blendModeFfmpegFilter(mode),
        'no FFmpeg blend equivalent',
      );
    }
    h.expectEq(
      blendModeFfmpegGraph(
        topLabel: 'top',
        bottomLabel: 'bg',
        outputLabel: 'out',
        mode: BlendMode.screen,
      ),
      '[top][bg]blend=c0_mode=screen:c1_mode=screen:c2_mode=screen'
      ':c3_mode=normal:all_opacity=1[out]',
    );
    h.expectEq(BlendMode.fromName('overlay'), BlendMode.overlay);
    h.expectThrows<FormatException>(() => BlendMode.fromName('vivid'));
  });

  h.test('pip graph scale and overlay position in pixels', () {
    final pip = PipTransform(x: 0.65, y: 0.6, widthFraction: 0.3);
    final graph = pip.toFfmpegGraph(
      backgroundLabel: 'bg',
      foregroundLabel: 'fg',
      outputLabel: 'out',
      canvasWidth: 1920,
      canvasHeight: 1080,
    );
    // 0.3*1920=576 (even), aspect height -2, x=1248, y=648.
    h.expectEq(
      graph,
      '[fg]scale=576:-2[pipfg];[bg][pipfg]overlay=x=1248:y=648'
      ':format=auto[out]',
    );
  });

  h.test('pip opacity, corner radius, rotation, flips', () {
    final pip = PipTransform(
      widthFraction: 0.25,
      heightFraction: 0.25,
      opacity: 0.8,
      cornerRadiusFraction: 0.1,
      rotationDegrees: 15,
      flipHorizontal: true,
    );
    final graph = pip.toFfmpegGraph(
      backgroundLabel: 'bg',
      foregroundLabel: 'fg',
      outputLabel: 'out',
      canvasWidth: 1280,
      canvasHeight: 720,
    );
    h.expectTrue(graph.contains('scale=320:180'));
    h.expectTrue(graph.contains('hflip'));
    h.expectTrue(graph.contains('format=rgba'));
    h.expectTrue(graph.contains('geq='));
    h.expectTrue(graph.contains('colorchannelmixer=aa=0.8'));
    h.expectTrue(graph.contains('rotate=0.2618'));
    h.expectTrue(graph.contains('c=none'));
  });

  h.test('pip corner presets and validation', () {
    final pip = PipTransform.inCorner(
      PipCorner.bottomRight,
      widthFraction: 0.3,
      heightFraction: 0.3,
      margin: 0.05,
    );
    h.expectClose(pip.x, 0.65, 1e-9);
    h.expectClose(pip.y, 0.65, 1e-9);
    final centre = PipTransform.inCorner(PipCorner.centre);
    h.expectClose(centre.x, 0.35, 1e-9);
    h.expectThrows<ArgumentError>(() => PipTransform(opacity: 1.2));
    h.expectThrows<ArgumentError>(
      () => PipTransform().toFfmpegGraph(
        backgroundLabel: 'bg',
        foregroundLabel: 'fg',
        outputLabel: 'out',
        canvasWidth: 0,
        canvasHeight: 720,
      ),
    );
  });

  h.test('pip json round trip', () {
    final pip = PipTransform(
      x: 0.1,
      y: 0.2,
      widthFraction: 0.4,
      rotationDegrees: -10,
      flipVertical: true,
    );
    h.expectEq(PipTransform.fromJson(pip.toJson()), pip);
  });

  h.test('polygon mask alpha: inside, outside, concave, feather', () {
    final triangle = PolygonMask(
      points: const [(x: 0.2, y: 0.2), (x: 0.8, y: 0.2), (x: 0.5, y: 0.8)],
      feather: 0,
    );
    h.expectClose(triangle.evaluateAlpha(0.5, 0.35), 1, 1e-9);
    h.expectClose(triangle.evaluateAlpha(0.1, 0.9), 0, 1e-9);
    h.expectClose(triangle.evaluateAlpha(0.9, 0.1), 0, 1e-9);
    // Concave L shape: the notch is outside.
    final ell = PolygonMask(
      points: const [
        (x: 0.1, y: 0.1),
        (x: 0.9, y: 0.1),
        (x: 0.9, y: 0.4),
        (x: 0.4, y: 0.4),
        (x: 0.4, y: 0.9),
        (x: 0.1, y: 0.9),
      ],
      feather: 0,
    );
    h.expectClose(ell.evaluateAlpha(0.7, 0.7), 0, 1e-9);
    h.expectClose(ell.evaluateAlpha(0.25, 0.7), 1, 1e-9);
    final feathered = PolygonMask(
      points: const [(x: 0.2, y: 0.2), (x: 0.8, y: 0.2), (x: 0.5, y: 0.8)],
      feather: 0.1,
    );
    h.expectClose(feathered.evaluateAlpha(0.5, 0.2), 0.5, 1e-9);
    h.expectThrows<ArgumentError>(
      () => PolygonMask(points: const [(x: 0.1, y: 0.1), (x: 0.2, y: 0.2)]),
    );
    h.expectThrows<ArgumentError>(
      () => PolygonMask(
        points: const [(x: -0.1, y: 0.1), (x: 0.8, y: 0.2), (x: 0.5, y: 0.8)],
      ),
    );
  });

  h.test('polygon mask json round trip + geq parity expression', () {
    final mask = PolygonMask(
      points: const [
        (x: 0.2, y: 0.2),
        (x: 0.8, y: 0.3),
        (x: 0.6, y: 0.8),
        (x: 0.3, y: 0.7),
      ],
      feather: 0.03,
      invert: true,
    );
    h.expectEq(Mask.fromJson(mask.toJson()), mask);
    final geq = mask.toFfmpegGeqFilter();
    h.expectTrue(geq.contains('mod('), 'crossing parity in geq');
    h.expectTrue(geq.contains('(1-('), 'invert applied');
    h.expectThrows<FormatException>(
      () => Mask.fromJson({
        'type': 'polygon',
        'points': [
          {'x': 2, 'y': 0.5},
        ],
      }),
    );
  });

  h.test('brush cutout: keep strokes cut out, erase punches holes', () {
    final keep = BrushMask(
      strokes: [
        BrushStroke(
          points: const [(x: 0.3, y: 0.5), (x: 0.7, y: 0.5)],
          radius: 0.1,
        ),
      ],
      feather: 0,
    );
    h.expectClose(keep.evaluateAlpha(0.5, 0.5), 1, 1e-9);
    h.expectClose(keep.evaluateAlpha(0.5, 0.55), 1, 1e-9);
    h.expectClose(keep.evaluateAlpha(0.5, 0.9), 0, 1e-9);
    h.expectClose(keep.evaluateAlpha(0.05, 0.5), 0, 1e-9);
    // Erase-only starts from the whole frame.
    final eraseOnly = BrushMask(
      strokes: [
        BrushStroke(points: const [(x: 0.5, y: 0.5)], radius: 0.1, erase: true),
      ],
      feather: 0,
    );
    h.expectClose(eraseOnly.evaluateAlpha(0.5, 0.5), 0, 1e-9);
    h.expectClose(eraseOnly.evaluateAlpha(0.1, 0.1), 1, 1e-9);
    // Stroke order: erase after keep removes, keep after erase adds.
    final ordered = BrushMask(
      strokes: [
        BrushStroke(points: const [(x: 0.5, y: 0.5)], radius: 0.2),
        BrushStroke(
            points: const [(x: 0.5, y: 0.5)], radius: 0.05, erase: true),
      ],
      feather: 0,
    );
    h.expectClose(ordered.evaluateAlpha(0.5, 0.5), 0, 1e-9);
    h.expectClose(ordered.evaluateAlpha(0.62, 0.5), 1, 1e-9);
    final feathered = BrushMask(
      strokes: [
        BrushStroke(points: const [(x: 0.5, y: 0.5)], radius: 0.1),
      ],
      feather: 0.1,
    );
    h.expectClose(feathered.evaluateAlpha(0.6, 0.5), 0.5, 1e-9);
    h.expectThrows<ArgumentError>(() => BrushMask(strokes: const []));
  });

  h.test('brush mask json round trip + geq expression', () {
    final mask = BrushMask(
      strokes: [
        BrushStroke(
          points: const [(x: 0.3, y: 0.4), (x: 0.6, y: 0.6)],
          radius: 0.08,
        ),
        BrushStroke(
            points: const [(x: 0.5, y: 0.5)], radius: 0.03, erase: true),
      ],
      feather: 0.02,
    );
    h.expectEq(Mask.fromJson(mask.toJson()), mask);
    final geq = mask.toFfmpegGeqFilter();
    h.expectTrue(geq.startsWith('format=rgba,geq='));
    h.expectTrue(geq.contains('max('), 'keep stroke max-combines');
    h.expectTrue(geq.contains('(1-('), 'erase stroke multiplies out');
  });
}
