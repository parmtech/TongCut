/// TongCut render layer (S7): effect-graph IR, FFmpeg filtergraph /
/// export-args compiler, and preview descriptor compiled from the same
/// graph at proxy scale (preview = export by construction).
///
/// GPU shader preview (I2) lives in `src/shader_preview.dart`: one
/// fixed Flutter fragment shader driven by uniforms resolved from
/// this same graph, plus a CPU reference implementing identical math
/// for headless golden tests and honest fallback. Real GPU/device
/// execution is NOT RUN yet; see [gpuShaderPreviewNotRun].
library;

export 'src/compiler.dart';
export 'src/ir.dart';
export 'src/preview.dart';
export 'src/shader_preview.dart';
export 'src/validation.dart';
