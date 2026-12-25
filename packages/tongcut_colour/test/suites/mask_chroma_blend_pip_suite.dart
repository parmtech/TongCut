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
}
