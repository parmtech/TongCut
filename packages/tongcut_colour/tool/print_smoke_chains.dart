/// Prints package-generated FFmpeg chains for tool/ffmpeg_smoke.sh,
/// one per line, so the smoke test exercises the exact strings the
/// models emit (not hand-copied approximations).
library;

// ignore_for_file: avoid_print

import 'package:tongcut_colour/tongcut_colour.dart';

void main(List<String> args) {
  final lutPath = args.isEmpty ? 'test/fixtures/identity2.cube' : args[0];

  // 1: adjustment (colorbalance/curves/hue + exposure + ...) + HSL + curves
  //    + wheels, applied to the background in the smoke graph.
  final adjustment = ColourAdjustment(
    brightness: 20,
    contrast: 10,
    saturation: 30,
    exposure: 10,
    shadows: 20,
    highlights: -10,
    temperature: 20,
    tint: 10,
    sharpness: 20,
    vignette: 30,
    grain: 10,
    fade: 10,
  );
  final hsl = HslAdjustments({
    HueBand.red: HslBandAdjustment(saturation: -30),
    HueBand.blue: HslBandAdjustment(hue: 20),
  });
  final curves = CurveSet(
    master: ToneCurve([
      CurvePoint(0, 0),
      CurvePoint(0.25, 0.18),
      CurvePoint(0.75, 0.82),
      CurvePoint(1, 1),
    ]),
  );
  final wheels = ColourWheels(
    lift: ColourWheel(x: 0.3),
    gain: ColourWheel(luminance: 0.2),
  );
  print([
    ...adjustment.toFfmpegFilters(),
    ...hsl.toFfmpegFilters(),
    curves.toFfmpegFilter()!,
    wheels.toFfmpegFilter()!,
  ].join(','));

  // 2: chroma key + despill for the green foreground.
  print(
    ChromaKey(
      keyColor: const RgbColor(0, 255, 0),
      similarity: 0.15,
      blend: 0.05,
      spill: 0.6,
    ).toFilterChain(),
  );

  // 3: feathered circle mask (geq alpha).
  print(
    CircleMask(radiusX: 0.35, radiusY: 0.35, feather: 0.08).toFfmpegGeqFilter(),
  );

  // 4: LUT (identity fixture) at full intensity.
  print(CubeLut.ffmpegFilterForPath(lutPath));

  // 5: blend mode graph fragment (top/bottom labels fixed for smoke).
  print(
    blendModeFfmpegGraph(
      topLabel: 'top',
      bottomLabel: 'bottom',
      outputLabel: 'out',
      mode: BlendMode.multiply,
      opacity: 0.8,
    ),
  );

  // 6: PiP graph fragment (320x180 canvas, labels fixed for smoke).
  print(
    PipTransform.inCorner(
      PipCorner.bottomRight,
      widthFraction: 0.35,
      heightFraction: 0.35,
      cornerRadiusFraction: 0.08,
      opacity: 0.9,
    ).toFfmpegGraph(
      backgroundLabel: 'bg',
      foregroundLabel: 'fg',
      outputLabel: 'out',
      canvasWidth: 320,
      canvasHeight: 180,
    ),
  );
}
