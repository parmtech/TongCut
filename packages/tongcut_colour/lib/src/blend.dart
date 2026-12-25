/// S13 blend modes -> FFmpeg `blend` filter.
///
/// The editor list follows the CapCut/Photoshop-style mode set. Modes
/// FFmpeg's `blend` cannot express (the HSL component modes hue /
/// saturation / colour / luminosity) are present in the enum with a
/// null [BlendMode.ffmpegName] and throw [UnsupportedError] if an
/// export filter is requested — they need a shader or a
/// `colorchannelmixer`/geq approximation, not a silent substitution.
/// Parity NOT RUN.
library;

import 'common.dart';

enum BlendMode {
  normal('normal'),
  darken('darken'),
  multiply('multiply'),
  burn('burn'), // colour burn
  lighten('lighten'),
  screen('screen'),
  dodge('dodge'), // colour dodge
  addition('addition'), // linear dodge (add)
  subtract('subtract'),
  divide('divide'),
  overlay('overlay'),
  softLight('softlight'),
  hardLight('hardlight'),
  vividLight('vividlight'),
  linearLight('linearlight'),
  pinLight('pinlight'),
  hardMix('hardmix'),
  difference('difference'),
  exclusion('exclusion'),
  negation('negation'),
  reflect('reflect'),
  glow('glow'),
  phoenix('phoenix'),
  average('average'),
  grainMerge('grainmerge'),
  grainExtract('grainextract'),

  /// HSL component modes: no `blend` equivalent.
  hue(null),
  saturation(null),
  colour(null),
  luminosity(null);

  const BlendMode(this.ffmpegName);

  /// `blend` mode name, or null when FFmpeg cannot express this mode.
  final String? ffmpegName;

  bool get isSupportedByFfmpeg => ffmpegName != null;

  static BlendMode fromName(String name) => BlendMode.values.firstWhere(
        (mode) => mode.name == name,
        orElse: () => throw FormatException('unknown blend mode "$name"'),
      );
}

/// Builds a `blend` filter for [mode] at [opacity] (0..1).
///
/// `blend` takes two inputs: top first, bottom second. Colour
/// components c0..c2 get the mode; alpha c3 stays `normal` so a
/// transparent top layer does not corrupt the output alpha the way
/// `all_mode` (which also blends alpha) can. [opacity] maps to
/// `all_opacity`. Approximation: blending happens per-component in the
/// stream's pixel format (usually YUV), not in RGB like most editors;
/// convert to `gbrp`/`rgba` first when RGB blending matters.
String blendModeFfmpegFilter(BlendMode mode, {double opacity = 1}) {
  checkRange(opacity, 0, 1, 'opacity');
  final name = mode.ffmpegName;
  if (name == null) {
    throw UnsupportedError(
      'blend mode ${mode.name} has no FFmpeg blend equivalent '
      '(HSL component mode); it needs a shader/geq approximation',
    );
  }
  return 'blend=c0_mode=$name:c1_mode=$name:c2_mode=$name'
      ':c3_mode=normal:all_opacity=${fmtNum(opacity)}';
}

/// Filtergraph fragment blending [topLabel] over [bottomLabel].
String blendModeFfmpegGraph({
  required String topLabel,
  required String bottomLabel,
  required String outputLabel,
  required BlendMode mode,
  double opacity = 1,
}) =>
    '[$topLabel][$bottomLabel]'
    '${blendModeFfmpegFilter(mode, opacity: opacity)}'
    '[$outputLabel]';
