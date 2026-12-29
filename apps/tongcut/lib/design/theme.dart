import 'package:material_ui/material_ui.dart';

import 'tokens.dart';
import '../l10n/app_locale.dart';

/// TongCut dark-carbon theme built from [TcColors] tokens.
///
/// [fontFamily]/[fontFamilyFallback] (N4c) carry the active UI
/// language's bundled script font (EN Latin / PA Gurmukhi / HI
/// Devanagari) into the theme typography, so every label — theme
/// styles and TcType styles alike, which specify no family —
/// renders with real glyphs for that script. The other bundled
/// families stay in the fallback chain for mixed-script text.
ThemeData tongCutTheme({String? fontFamily, List<String>? fontFamilyFallback}) {
  const scheme = ColorScheme.dark(
    primary: TcColors.matteLemon,
    onPrimary: TcColors.onMatteLemon,
    secondary: TcColors.matteLemonDim,
    onSecondary: TcColors.onMatteLemon,
    surface: TcColors.carbon800,
    onSurface: TcColors.textPrimary,
    surfaceContainerLowest: TcColors.carbon900,
    surfaceContainerLow: TcColors.carbon700,
    surfaceContainer: TcColors.carbon700,
    surfaceContainerHigh: TcColors.carbon600,
    surfaceContainerHighest: TcColors.carbon500,
    outline: TcColors.outline,
    outlineVariant: TcColors.carbon500,
  );
  return ThemeData(
    fontFamily: fontFamily,
    fontFamilyFallback: fontFamilyFallback,
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    scaffoldBackgroundColor: TcColors.carbon800,
    // Slice 13 touch targets: padded tap targets everywhere, and
    // icon/text buttons never below the 48dp platform minimum
    // even when a sheet asks for compact density.
    materialTapTargetSize: MaterialTapTargetSize.padded,
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size(48, 48),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 48),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: TcColors.carbon800,
      foregroundColor: TcColors.textPrimary,
      elevation: 0,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      color: TcColors.carbon700,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(TcRadius.lg),
        side: const BorderSide(color: TcColors.carbon500),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: TcColors.matteLemon,
        foregroundColor: TcColors.onMatteLemon,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(TcRadius.pill),
        ),
        minimumSize: const Size(48, 48),
        tapTargetSize: MaterialTapTargetSize.padded,
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: TcColors.carbon600,
      selectedColor: TcColors.matteLemon,
      labelStyle: TcType.label,
      // Selected chips sit on Matte Lemon: label must be the dark
      // onMatteLemon, not the light unselected label colour
      // (contrast fix from effects-track screenshot).
      secondaryLabelStyle: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.4,
        color: TcColors.onMatteLemon,
      ),
      checkmarkColor: TcColors.onMatteLemon,
      side: const BorderSide(color: TcColors.carbon500),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(TcRadius.pill),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: TcColors.carbon600,
      contentTextStyle: TcType.body,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(TcRadius.md),
      ),
    ),
    dividerTheme: const DividerThemeData(color: TcColors.carbon500),
    textTheme: const TextTheme(
      displaySmall: TcType.display,
      headlineSmall: TcType.headline,
      titleMedium: TcType.title,
      bodyMedium: TcType.body,
      bodySmall: TcType.bodySecondary,
      labelSmall: TcType.label,
    ),
  );
}

/// Honest placeholder notice: unbuilt features say which slice builds them,
/// instead of pretending to work.
void showComingIn(BuildContext context, String feature, String slice) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(context.t('{0} — coming in {1}', [feature, slice])),
      ),
    );
}
