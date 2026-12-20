import 'package:flutter/material.dart';

/// Brand tokens from `branding/tokens.json`. Reference these; never hardcode brand hexes elsewhere.
abstract final class Brand {
  static const tomato = Color(0xFFF2542D);
  static const tomatoOnDark = Color(0xFFFF7A55);
  static const charcoal = Color(0xFF1E1B18);
  static const cream = Color(0xFFFFF8EE);
  static const herb = Color(0xFF23744A);
  static const themedIconBg = Color(0xFFE9E4DC);

  static const displayFont = 'BricolageGrotesque';
  static const uiFont = 'Inter';

  static const markAsset = 'assets/branding/mark.svg';
  static const lockupAsset = 'assets/branding/lockup-horizontal.svg';
  static const lockupOnDarkAsset = 'assets/branding/lockup-horizontal-dark.svg';
}

abstract final class BrandTheme {
  static ThemeData get light => _build(Brightness.light);
  static ThemeData get dark => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: Brand.tomato,
      brightness: brightness,
      primary: isDark ? Brand.tomatoOnDark : Brand.tomato,
      onPrimary: isDark ? Brand.charcoal : Colors.white,
      tertiary: Brand.herb,
      onTertiary: Colors.white,
      surface: isDark ? Brand.charcoal : Brand.cream,
      onSurface: isDark ? Brand.cream : Brand.charcoal,
    );
    // Small text in Tomato on Cream fails contrast: text-like accents use Charcoal on light.
    final textAccent = isDark ? Brand.tomatoOnDark : Brand.charcoal;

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
        color: isDark ? const Color(0xFF2A2622) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        clipBehavior: Clip.antiAlias,
      ),
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: textAccent)),
      outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(foregroundColor: textAccent)),
      chipTheme: base.chipTheme.copyWith(labelStyle: textTheme.labelMedium?.copyWith(color: scheme.onSurface)),
      inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder()),
    );
  }
}
