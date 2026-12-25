/// TongCut's own caption style presets.
///
/// Original designs for TongCut (Matte Lemon brand colour included);
/// not copied from any other editor's preset library.
library;

import 'caption.dart';
import 'model.dart';

/// A named, ready-to-apply [CaptionStyle].
class CaptionStylePreset {
  const CaptionStylePreset({
    required this.id,
    required this.name,
    required this.description,
    required this.style,
  });

  final String id;
  final String name;
  final String description;
  final CaptionStyle style;
}

/// All built-in caption presets, in display order.
final List<CaptionStylePreset> captionStylePresets = List.unmodifiable([
  CaptionStylePreset(
    id: 'tong-classic',
    name: 'Tong Classic',
    description: 'White semibold text with a soft shadow, bottom centre. '
        'Safe default for any footage.',
    style: CaptionStyle(
      font: FontRef(family: 'Noto Sans', weight: 600),
      fontSizePx: 42,
      color: TextColor.white,
      shadow: TextShadow(offsetXPx: 2, offsetYPx: 2, blurPx: 4),
    ),
  ),
  CaptionStylePreset(
    id: 'matte-lemon-pop',
    name: 'Matte Lemon Pop',
    description: 'TongCut Matte Lemon bold text with a heavy black '
        'outline, made for vertical short-form video.',
    style: CaptionStyle(
      font: FontRef(family: 'Noto Sans', weight: 800),
      fontSizePx: 54,
      color: TextColor.matteLemon,
      stroke: TextStroke(widthPx: 6, color: TextColor.black),
      marginVerticalPx: 120,
    ),
  ),
  CaptionStylePreset(
    id: 'bold-outline',
    name: 'Bold Outline',
    description: 'Large white extra-bold text, thick outline, no box. '
        'Reads over busy backgrounds.',
    style: CaptionStyle(
      font: FontRef(family: 'Noto Sans', weight: 800),
      fontSizePx: 56,
      color: TextColor.white,
      stroke: TextStroke(widthPx: 8, color: TextColor.black),
      marginVerticalPx: 100,
    ),
  ),
  CaptionStylePreset(
    id: 'clean-box',
    name: 'Clean Box',
    description: 'White text on a translucent black box, '
        'broadcast-subtitle feel.',
    style: CaptionStyle(
      font: FontRef(family: 'Noto Sans', weight: 500),
      fontSizePx: 40,
      color: TextColor.white,
      backgroundColor: const TextColor(0xB3000000),
    ),
  ),
  CaptionStylePreset(
    id: 'minimal-lower-third',
    name: 'Minimal Lower Third',
    description: 'Small left-aligned text low in the frame for '
        'documentary/interview captions.',
    style: CaptionStyle(
      font: FontRef(family: 'Noto Sans', weight: 400),
      fontSizePx: 34,
      color: TextColor.white,
      backgroundColor: const TextColor(0x80000000),
      alignment: TextAlignment.left,
      marginVerticalPx: 64,
      marginHorizontalPx: 64,
    ),
  ),
  CaptionStylePreset(
    id: 'gurmukhi-readable',
    name: 'Gurmukhi Readable',
    description: 'Larger size and line spacing for Punjabi/Gurmukhi '
        'captions, using the recommended bundled Gurmukhi font so '
        'matras and pairin letters stay legible.',
    style: CaptionStyle(
      font: FontRef(
        family: recommendedGurmukhiFont.family,
        weight: 600,
        source: FontSource.bundled,
        fallbacks: recommendedGurmukhiFont.fallbacks,
      ),
      fontSizePx: 48,
      color: TextColor.white,
      stroke: TextStroke(widthPx: 4, color: TextColor.black),
      lineSpacingPx: 10,
      marginVerticalPx: 72,
    ),
  ),
  CaptionStylePreset(
    id: 'top-banner',
    name: 'Top Banner',
    description: 'Matte Lemon text on a dark box at the top, for when '
        'the bottom of frame is already busy.',
    style: CaptionStyle(
      font: FontRef(family: 'Noto Sans', weight: 700),
      fontSizePx: 44,
      color: TextColor.matteLemon,
      backgroundColor: const TextColor(0xCC1A1A1A),
      verticalPosition: CaptionVerticalPosition.top,
      marginVerticalPx: 56,
    ),
  ),
]);

/// Looks up a preset by [id]; returns null when unknown.
CaptionStylePreset? captionPresetById(String id) {
  for (final preset in captionStylePresets) {
    if (preset.id == id) {
      return preset;
    }
  }
  return null;
}
