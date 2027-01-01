/// Photo-mode rendering of the own photo-effect library
/// (slice B, blueprint 3.9).
///
/// The same 8 own presets that ride timeline photo clips
/// (editor/effect_library.dart, FFmpeg fragments) are offered
/// in the photo-mode screen. Photo mode renders with dart:ui,
/// so each preset is expressed here as the closest shared
/// primitive — a colour matrix, a border, a dot overlay, or a
/// blurred glow copy — with the SAME parameters as the
/// FFmpeg definition where a matrix exists (sepia/duotone
/// coefficients are copied from the fragment definitions).
/// Preview and photo export both consume this file, so they
/// cannot drift from each other; where dart:ui cannot match
/// the FFmpeg fragment exactly (faded-film grain, halftone
/// pixelize, cross-process curves), the approximation is
/// stated in the UI and export warnings, never silent.
library;

import '../editor/effect_library.dart';

/// Photo-category presets for the photo-mode screen, in
/// library order.
List<LibraryEffectPreset> get photoModeEffects =>
    libraryEffectsIn(EffectCategory.photo);

bool isPhotoModeEffect(String id) =>
    photoModeEffects.any((preset) => preset.id == id);

/// How one effect renders in photo mode.
enum PhotoEffectRender {
  /// Colour matrix over the whole canvas.
  matrix,

  /// White instant-print border (thicker bottom).
  instantBorder,

  /// Grey matrix + deterministic dot-screen overlay.
  halftoneDots,

  /// Blurred screen-blend copy over the photo.
  softGlow,
}

PhotoEffectRender photoEffectRenderKind(String id) => switch (id) {
  'photo-instant' => PhotoEffectRender.instantBorder,
  'photo-halftone' => PhotoEffectRender.halftoneDots,
  'photo-soft-glow' => PhotoEffectRender.softGlow,
  _ => PhotoEffectRender.matrix,
};

/// True when the dart:ui rendering is an approximation of
/// the timeline FFmpeg fragment (labelled, not silent).
bool photoEffectIsApproximation(String id) => switch (id) {
  'photo-faded-film' || 'photo-halftone' || 'photo-cross' => true,
  _ => false,
};

List<double> _lerpMatrix(List<double> full, double t) {
  const identity = <double>[
    1, 0, 0, 0, 0, //
    0, 1, 0, 0, 0,
    0, 0, 1, 0, 0,
    0, 0, 0, 1, 0,
  ];
  return [
    for (var i = 0; i < 20; i++) identity[i] + (full[i] - identity[i]) * t,
  ];
}

/// Colour matrix for [id] at [strength] 0..1, or null for
/// overlay-only effects. Coefficients mirror
/// effect_library.dart fragments:
/// - sepia: exact colorchannelmixer matrix;
/// - duotone: grey -> carbon(24,24,28)..lemon ramp
///   (lutrgb r=24+0.82v, g=24+0.79v, b=28+0.36v);
/// - bw-contrast: desaturate + contrast slope (curves approx);
/// - faded-film: lifted blacks + warm balance (curves approx,
///   grain not modelled);
/// - cross: per-channel lift/slope (curves approx);
/// - halftone: grey + contrast (dot overlay separate);
/// - soft-glow: gentle lift under the blurred copy.
List<double>? photoEffectColorMatrix(String id, double strength) {
  final s = strength.clamp(0.0, 1.0);
  if (s <= 0) return null;
  const lr = 0.2126, lg = 0.7152, lb = 0.0722;
  switch (id) {
    case 'photo-sepia':
      return _lerpMatrix([
        0.393, 0.769, 0.189, 0, 0, //
        0.349, 0.686, 0.168, 0, 0,
        0.272, 0.534, 0.131, 0, 0,
        0, 0, 0, 1, 0,
      ], s);
    case 'photo-duotone':
      return _lerpMatrix([
        0.82 * lr, 0.82 * lg, 0.82 * lb, 0, 24, //
        0.79 * lr, 0.79 * lg, 0.79 * lb, 0, 24,
        0.36 * lr, 0.36 * lg, 0.36 * lb, 0, 28,
        0, 0, 0, 1, 0,
      ], s);
    case 'photo-bw-contrast':
      final slope = 1 + 0.36 * s;
      final offset = -0.18 * s * 255;
      return _lerpMatrix([
        slope * lr, slope * lg, slope * lb, 0, offset, //
        slope * lr, slope * lg, slope * lb, 0, offset,
        slope * lr, slope * lg, slope * lb, 0, offset,
        0, 0, 0, 1, 0,
      ], 1);
    case 'photo-faded-film':
      // Lifted blacks (0 -> 0.16s), compressed whites, warm.
      final slope = 1 - 0.24 * s;
      return [
        slope * (1 + 0.08 * s), 0, 0, 0, 0.16 * s * 255, //
        0, slope * (1 + 0.03 * s), 0, 0, 0.15 * s * 255,
        0, 0, slope * (1 - 0.08 * s), 0, 0.14 * s * 255,
        0, 0, 0, 1, 0,
      ];
    case 'photo-cross':
      return [
        1 - 0.13 * s, 0, 0, 0, 0.08 * s * 255, //
        0, 1 - 0.05 * s, 0, 0, -0.02 * s * 255,
        0, 0, 1 - 0.22 * s, 0, 0.12 * s * 255,
        0, 0, 0, 1, 0,
      ];
    case 'photo-halftone':
      final slope = 1 + 0.4 * s;
      final offset = -0.2 * s * 255;
      return [
        slope * lr, slope * lg, slope * lb, 0, offset, //
        slope * lr, slope * lg, slope * lb, 0, offset,
        slope * lr, slope * lg, slope * lb, 0, offset,
        0, 0, 0, 1, 0,
      ];
    case 'photo-soft-glow':
      return _lerpMatrix([
        1.06, 0, 0, 0, 6, //
        0, 1.06, 0, 0, 6,
        0, 0, 1.06, 0, 6,
        0, 0, 0, 1, 0,
      ], s);
    default:
      return null;
  }
}

/// Instant border fractions (of canvas size) at [strength],
/// mirroring the FFmpeg pad: 6% sides, 5% top, 17% bottom
/// (0.22 total height pad minus 0.05 top) at full strength.
({double side, double top, double bottom}) photoInstantBorder(double strength) {
  final s = strength.clamp(0.0, 1.0);
  return (side: 0.06 * s, top: 0.05 * s, bottom: 0.17 * s);
}

/// Halftone dot spacing in pixels at [strength] for a canvas
/// of [width] (mirrors pixelize block 3+9s at 1080-class,
/// scaled by canvas width, bounded for preview/export).
double photoHalftoneSpacing(double strength, double width) {
  final s = strength.clamp(0.0, 1.0);
  return ((3 + 9 * s) * width / 1080).clamp(3.0, 48.0);
}
