import 'package:material_ui/material_ui.dart';

/// TongCut design tokens (S4). Own branding: Matte Lemon on dark carbon.
/// No third-party (CapCut) assets, fonts, or trademarks.
abstract final class TcColors {
  /// Tong brand accent.
  static const matteLemon = Color(0xFFE8E277);
  static const matteLemonDim = Color(0xFFB9B45C);
  static const onMatteLemon = Color(0xFF1C1C10);

  // Dark carbon surfaces, darkest (preview stage) to lightest (raised).
  static const carbon900 = Color(0xFF0B0B0D);
  static const carbon800 = Color(0xFF121216);
  static const carbon700 = Color(0xFF1A1A20);
  static const carbon600 = Color(0xFF23232B);
  static const carbon500 = Color(0xFF2E2E38);
  static const outline = Color(0xFF3A3A46);

  static const textPrimary = Color(0xFFF4F4F0);
  static const textSecondary = Color(0xFFB8B8C0);
  // #9696A2: AA normal text (>=4.5:1) on every carbon surface
  // incl. carbon500 (4.59:1); the old #7E7E8A failed on
  // carbon700+ (4.32:1 and below) — slice-13 contrast audit.
  static const textMuted = Color(0xFF9696A2);

  // Timeline track hues (own palette, colour-coded by track kind).
  static const trackVideo = Color(0xFF5B7FB8);
  static const trackOverlay = Color(0xFF7A6BC0);
  static const trackText = Color(0xFF4FA08A);
  static const trackSticker = Color(0xFFC07A4F);
  static const trackAudio = Color(0xFF4F9E5B);
  static const trackCaption = Color(0xFFB85B8A);
  static const trackEffect = Color(0xFF8A8A4F);
}

abstract final class TcSpacing {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 16.0;
  static const lg = 24.0;
  static const xl = 32.0;
  static const xxl = 48.0;
}

abstract final class TcRadius {
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const pill = 999.0;
}

/// Type scale. System font for now; bundled Punjabi/Gurmukhi font is S9.
abstract final class TcType {
  static const display = TextStyle(
    fontSize: 32,
    fontWeight: FontWeight.w800,
    letterSpacing: -0.5,
    color: TcColors.textPrimary,
  );
  static const headline = TextStyle(
    fontSize: 22,
    fontWeight: FontWeight.w700,
    color: TcColors.textPrimary,
  );
  static const title = TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.w600,
    color: TcColors.textPrimary,
  );
  static const body = TextStyle(fontSize: 14, color: TcColors.textPrimary);
  static const bodySecondary = TextStyle(
    fontSize: 14,
    color: TcColors.textSecondary,
  );
  static const caption = TextStyle(fontSize: 12, color: TcColors.textMuted);
  static const label = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.4,
    color: TcColors.textSecondary,
  );
}

/// Responsive layout classes (blueprint section 6).
enum TcLayout { phone, tablet, desktop }

abstract final class TcBreakpoints {
  static const tabletMin = 600.0;
  static const desktopMin = 1100.0;

  static TcLayout ofWidth(double width) {
    if (width < tabletMin) return TcLayout.phone;
    if (width <= desktopMin) return TcLayout.tablet;
    return TcLayout.desktop;
  }

  static TcLayout of(BuildContext context) =>
      ofWidth(MediaQuery.sizeOf(context).width);
}

extension TcLayoutX on TcLayout {
  bool get isPhone => this == TcLayout.phone;
  bool get isTablet => this == TcLayout.tablet;
  bool get isDesktop => this == TcLayout.desktop;

  /// Horizontal page padding per layout class.
  double get pagePadding => switch (this) {
    TcLayout.phone => TcSpacing.md,
    TcLayout.tablet => TcSpacing.lg,
    TcLayout.desktop => TcSpacing.xl,
  };

  /// Draft/template grid columns per layout class.
  int get gridColumns => switch (this) {
    TcLayout.phone => 2,
    TcLayout.tablet => 3,
    TcLayout.desktop => 4,
  };
}
