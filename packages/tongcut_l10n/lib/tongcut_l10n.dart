/// TongCut UI localisation model layer (S17).
///
/// Pure Dart, zero dependencies, no network types. Contains the
/// English / Punjabi (Gurmukhi) / Hindi (Devanagari) string catalog
/// (82 keys × 3 locales), BCP 47 locale parsing with script-aware
/// fallback to English, placeholder substitution and completeness
/// reporting. See `docs/ACCESSIBILITY.md` at the S17 root for the
/// accessibility checklist that pairs with this catalog.
///
/// NOT in this package (UI/platform layer, not run here): Flutter
/// `Localizations` wiring, reading the OS locale, bundling
/// Gurmukhi/Devanagari fonts, screen-reader traversal on a device.
/// Translations still need a native-speaker review before release.
library;

export 'src/catalog.dart';
export 'src/locale.dart';
export 'src/strings.dart';
export 'src/ui_catalog_data.dart';
export 'src/ui_strings.dart';
