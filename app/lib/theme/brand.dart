import 'package:flutter/material.dart';

import 'accent.dart';

/// Brand tokens from `branding/tokens.json`. Reference these; never hardcode brand hexes elsewhere.
abstract final class Brand {
  static const tomato = Color(0xFFF2542D);
  static const tomatoOnDark = Color(0xFFFF7A55);
  static const charcoal = Color(0xFF1E1B18);
  static const cream = Color(0xFFFFF8EE);
  static const herb = Color(0xFF23744A);
  static const themedIconBg = Color(0xFFE9E4DC);

  // AMOLED black: pure black surfaces, near-black cards with a subtle outline.
  static const amoledBlack = Color(0xFF000000);
  static const amoledCard = Color(0xFF0A0A0A);
  static const amoledOutline = Color(0x29FFFFFF); // white 16%: cards stay distinguishable

  static const displayFont = 'BricolageGrotesque';
  static const uiFont = 'Inter';

  static const markAsset = 'assets/branding/mark.svg';
  static const lockupAsset = 'assets/branding/lockup-horizontal.svg';
  static const lockupOnDarkAsset = 'assets/branding/lockup-horizontal-dark.svg';
}

abstract final class BrandTheme {
  static ThemeData get light => build(Brightness.light);
  static ThemeData get dark => build(Brightness.dark);

  /// Dark with pure #000000 backgrounds and surfaces (saves power on OLED screens).
  static ThemeData get amoled => build(Brightness.dark, amoled: true);

  /// A theme with [accent] as its primary colour (Tomato by default). [wallpaper] is the phone's
  /// own colour for this brightness, used when the accent is [Accent.wallpaper].
  static ThemeData build(
    Brightness brightness, {
    bool amoled = false,
    Accent accent = Accent.tomato,
    Color? wallpaper,
  }) {
    final isDark = brightness == Brightness.dark;
    // Cards are the lightest dark surface: an accent that reads on them reads everywhere.
    final darkCard = amoled ? Brand.amoledCard : const Color(0xFF2A2622);
    final raw = accent == Accent.wallpaper && wallpaper != null ? wallpaper : accent.forBrightness(brightness);
    // In dark themes the accent is also text (buttons, links), so it must read on the background.
    final primary = fitAccent(raw, against: isDark ? darkCard : null);
    var scheme = ColorScheme.fromSeed(
      seedColor: accent == Accent.tomato ? Brand.tomato : primary,
      brightness: brightness,
      primary: primary,
      // Charcoal or white, whichever meets AA (Charcoal on Tomato: white is only 3.2:1).
      onPrimary: onAccent(primary),
      tertiary: Brand.herb,
      onTertiary: Colors.white,
      surface: isDark ? Brand.charcoal : Brand.cream,
      onSurface: isDark ? Brand.cream : Brand.charcoal,
    );
    if (amoled) {
      scheme = scheme.copyWith(
        surface: Brand.amoledBlack,
        surfaceDim: Brand.amoledBlack,
        surfaceBright: Brand.amoledCard,
        surfaceContainerLowest: Brand.amoledBlack,
        surfaceContainerLow: Brand.amoledBlack,
        surfaceContainer: Brand.amoledCard,
        surfaceContainerHigh: Brand.amoledCard,
        surfaceContainerHighest: const Color(0xFF161616),
        outlineVariant: Brand.amoledOutline,
        // Herb on black is too dark for text: tertiary containers carry the banners.
        tertiaryContainer: const Color(0xFF0F2A1C),
        onTertiaryContainer: const Color(0xFFB8E6C9),
      );
    }
    // Outlined surfaces (cards, dialogs, sheets) on AMOLED, so they stand out from the black.
    final outline = amoled ? const BorderSide(color: Brand.amoledOutline) : BorderSide.none;
    // Small text in Tomato on Cream fails contrast: text-like accents use Charcoal on light.
    final textAccent = isDark ? primary : Brand.charcoal;

    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: Brand.uiFont,
      scaffoldBackgroundColor: scheme.surface,
    );
    TextStyle? display(TextStyle? s) =>
        s?.copyWith(fontFamily: Brand.displayFont, fontWeight: FontWeight.w800, letterSpacing: -0.5);
    final t = base.textTheme;
    final textTheme = t
        .copyWith(
          displayLarge: display(t.displayLarge),
          displayMedium: display(t.displayMedium),
          displaySmall: display(t.displaySmall),
          headlineLarge: display(t.headlineLarge),
          headlineMedium: display(t.headlineMedium),
          headlineSmall: display(t.headlineSmall),
          titleLarge: display(t.titleLarge),
          titleMedium: t.titleMedium?.copyWith(fontWeight: FontWeight.w600),
          titleSmall: t.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          labelLarge: t.labelLarge?.copyWith(fontWeight: FontWeight.w600),
        )
        .apply(bodyColor: scheme.onSurface, displayColor: scheme.onSurface);

    return base.copyWith(
      textTheme: textTheme,
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        titleTextStyle: textTheme.titleLarge,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: isDark ? darkCard : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: outline),
        clipBehavior: Clip.antiAlias,
      ),
      dialogTheme: amoled
          ? DialogThemeData(
              backgroundColor: Brand.amoledCard,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28), side: outline),
            )
          : null,
      bottomSheetTheme: amoled
          ? BottomSheetThemeData(
              backgroundColor: Brand.amoledCard,
              shape: RoundedRectangleBorder(
                borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
                side: outline,
              ),
            )
          : null,
      popupMenuTheme: amoled
          ? PopupMenuThemeData(
              color: Brand.amoledCard,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: outline),
            )
          : null,
      dividerTheme: amoled ? const DividerThemeData(color: Brand.amoledOutline) : null,
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: textAccent)),
      outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(foregroundColor: textAccent)),
      chipTheme: base.chipTheme.copyWith(labelStyle: textTheme.labelMedium?.copyWith(color: scheme.onSurface)),
      inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder()),
    );
  }
}
