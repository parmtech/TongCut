/// TongCut stabilization / motion-tracking / optical-flow layer
/// (S14): own transform-based stabilization model + FFmpeg deshake
/// builder (libvidstab is GPL and excluded), motion-track model with
/// interpolation/confidence/manual correction and layer attachment,
/// minterpolate slow-motion model with honest warnings,
/// reverse/freeze builders, and the classic-CV NCC template
/// tracker (point/object, no AI). Pure Dart, zero dependencies,
/// no rendering.
library;

export 'src/cv_tracker.dart';
export 'src/ffmpeg_expr.dart';
export 'src/geometry.dart';
export 'src/reverse_freeze.dart';
export 'src/slowmo.dart';
export 'src/stabilization.dart';
export 'src/tracking.dart';
