/// TongCut's own beauty presets (S15). Names and values are original to
/// this project; no third-party preset names, assets or values are used.
library;

import 'beauty_params.dart';

/// A named, ready-made [BeautySettings] the user can then tweak.
class BeautyPreset {
  const BeautyPreset({
    required this.id,
    required this.name,
    required this.description,
    required this.settings,
  });

  /// Stable id stored in projects (never reuse for a different look).
  final String id;
  final String name;
  final String description;
  final BeautySettings settings;
}

/// All built-in presets, in UI order. `original` first.
final List<BeautyPreset> beautyPresets = List<BeautyPreset>.unmodifiable(
  <BeautyPreset>[
    BeautyPreset(
      id: 'original',
      name: 'Original',
      description: 'No beauty effect at all.',
      settings: BeautySettings.identity,
    ),
    BeautyPreset(
      id: 'bare-glow',
      name: 'Bare Glow',
      description: 'Light skin retouch, nothing reshaped.',
      settings: BeautySettings(strengths: const {
        BeautyParameter.skinSmooth: 35,
        BeautyParameter.blemishRemoval: 30,
        BeautyParameter.darkCircleReduction: 25,
        BeautyParameter.teethWhitening: 20,
        BeautyParameter.eyeBrightening: 25,
      }),
    ),
    BeautyPreset(
      id: 'matte-lemon-fresh',
      name: 'Matte Lemon Fresh',
      description: 'TongCut signature fresh daytime look.',
      settings: BeautySettings(
        strengths: const {
          BeautyParameter.skinSmooth: 45,
          BeautyParameter.blemishRemoval: 40,
          BeautyParameter.darkCircleReduction: 35,
          BeautyParameter.teethWhitening: 35,
          BeautyParameter.eyeBrightening: 40,
          BeautyParameter.faceSlim: 15,
          BeautyParameter.blush: 35,
          BeautyParameter.lipstick: 30,
          BeautyParameter.brows: 25,
          BeautyParameter.lashes: 20,
          BeautyParameter.portraitLight: 30,
        },
        colours: {
          BeautyColourSlot.lipstick: RgbaColor.fromHex('#C96F5A'),
          BeautyColourSlot.blush: RgbaColor.fromHex('#E8A08A'),
          BeautyColourSlot.brows: RgbaColor.fromHex('#4A3525'),
        },
        portraitLightStyle: PortraitLightStyle.window,
        blushStyle: BlushStyle.sunKissed,
      ),
    ),
    BeautyPreset(
      id: 'studio-portrait',
      name: 'Studio Portrait',
      description: 'Stronger retouch and portrait lighting.',
      settings: BeautySettings(
        strengths: const {
          BeautyParameter.skinSmooth: 60,
          BeautyParameter.blemishRemoval: 55,
          BeautyParameter.darkCircleReduction: 50,
          BeautyParameter.teethWhitening: 45,
          BeautyParameter.eyeBrightening: 50,
          BeautyParameter.faceSlim: 25,
          BeautyParameter.jawReshape: 20,
          BeautyParameter.cheekReshape: 15,
          BeautyParameter.noseReshape: 15,
          BeautyParameter.eyeReshape: 20,
          BeautyParameter.portraitLight: 65,
        },
        portraitLightStyle: PortraitLightStyle.softbox,
      ),
    ),
    BeautyPreset(
      id: 'festival-colour',
      name: 'Festival Colour',
      description: 'Bold makeup, lenses and hair tint.',
      settings: BeautySettings(
        strengths: const {
          BeautyParameter.skinSmooth: 40,
          BeautyParameter.eyeBrightening: 45,
          BeautyParameter.lipstick: 75,
          BeautyParameter.blush: 55,
          BeautyParameter.eyeshadow: 65,
          BeautyParameter.eyeliner: 60,
          BeautyParameter.brows: 45,
          BeautyParameter.lashes: 70,
          BeautyParameter.contactLenses: 60,
          BeautyParameter.hairColour: 40,
          BeautyParameter.portraitLight: 40,
        },
        colours: {
          BeautyColourSlot.lipstick: RgbaColor.fromHex('#B03060'),
          BeautyColourSlot.blush: RgbaColor.fromHex('#E0708A'),
          BeautyColourSlot.eyeshadow: RgbaColor.fromHex('#7A5AA0'),
          BeautyColourSlot.eyeliner: RgbaColor.fromHex('#1A1A1A'),
          BeautyColourSlot.lenses: RgbaColor.fromHex('#8A6A3A'),
          BeautyColourSlot.hair: RgbaColor.fromHex('#5A3A6A'),
        },
        portraitLightStyle: PortraitLightStyle.neonGlow,
        blushStyle: BlushStyle.swept,
        lensStyle: LensStyle.honey,
      ),
    ),
    BeautyPreset(
      id: 'soft-matte',
      name: 'Soft Matte',
      description: 'Muted makeup with gentle reshape.',
      settings: BeautySettings(
        strengths: const {
          BeautyParameter.skinSmooth: 55,
          BeautyParameter.blemishRemoval: 45,
          BeautyParameter.darkCircleReduction: 40,
          BeautyParameter.faceSlim: 20,
          BeautyParameter.chinReshape: 10,
          BeautyParameter.lipReshape: 15,
          BeautyParameter.lipstick: 45,
          BeautyParameter.blush: 30,
          BeautyParameter.eyeshadow: 35,
          BeautyParameter.brows: 35,
          BeautyParameter.lashes: 35,
        },
        colours: {
          BeautyColourSlot.lipstick: RgbaColor.fromHex('#A85A50'),
          BeautyColourSlot.blush: RgbaColor.fromHex('#D89A8A'),
          BeautyColourSlot.eyeshadow: RgbaColor.fromHex('#9A7A6A'),
          BeautyColourSlot.brows: RgbaColor.fromHex('#3A2A1E'),
        },
      ),
    ),
  ],
);

BeautyPreset? beautyPresetById(String id) {
  for (final preset in beautyPresets) {
    if (preset.id == id) return preset;
  }
  return null;
}
