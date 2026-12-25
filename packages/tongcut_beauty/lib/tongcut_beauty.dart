/// TongCut beauty, templates and photo-mode model layer (S15+S16).
///
/// Pure Dart, zero dependencies, no network types. Contains the beauty
/// parameter/preset model, a 468-point landmark abstraction (no model
/// bundled — a permissively licensed model still must be chosen), the
/// shader-uniform mapping design, before/after state, the
/// on-device-only privacy guarantee, the templates model with
/// placeholders and per-asset licence records, and photo-mode
/// crop/filter/beauty/text/sticker/collage math.
///
/// I4 adds pipeline.dart: deterministic landmark->plan wiring, synthetic
/// fixture face/image, CPU reference render, and GLSL sources whose
/// uniform names are contract-tested against shader_uniforms.dart.
///
/// NOT in this package (platform layer, not run here): real face
/// detection/landmark inference (no model chosen), GPU shader
/// compile/run, device real-time proof.
library;

export 'src/beauty_params.dart';
export 'src/before_after.dart';
export 'src/landmarks.dart';
export 'src/photo_mode.dart';
export 'src/pipeline.dart';
export 'src/presets.dart';
export 'src/privacy.dart';
export 'src/shader_uniforms.dart';
export 'src/templates.dart';
