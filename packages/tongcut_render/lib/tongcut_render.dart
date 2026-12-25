/// TongCut render layer (S7): effect-graph IR, FFmpeg filtergraph /
/// export-args compiler, and preview descriptor compiled from the same
/// graph at proxy scale (preview = export by construction).
///
/// GPU shader preview is platform-layer work and is NOT RUN here; see
/// [gpuShaderPreviewNotRun].
library;

export 'src/compiler.dart';
export 'src/ir.dart';
export 'src/preview.dart';
export 'src/validation.dart';
