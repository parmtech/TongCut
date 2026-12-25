/// TongCut S12+S13 colour: adjustment, HSL, curves, wheels, LUT,
/// adjustment layers, masks, chroma key, blend modes, PiP.
///
/// Pure Dart, zero dependencies. Every model maps to FFmpeg filter
/// arguments for export; GPU preview parity per tool is NOT RUN
/// (needs a device) and documented per-file where the FFmpeg mapping
/// is an approximation of the preview model.
library;

export 'src/adjustment.dart';
export 'src/adjustment_layer.dart';
export 'src/blend.dart';
export 'src/chroma.dart';
export 'src/common.dart';
export 'src/curves.dart';
export 'src/hsl.dart';
export 'src/lut.dart';
export 'src/mask.dart';
export 'src/pip.dart';
export 'src/wheels.dart';
