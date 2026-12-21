import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/theme/accent.dart';
import 'package:sousbro/theme/brand.dart';

/// Every accent in every theme (Light, Dark, AMOLED black).
Map<String, ThemeData> _themes(Accent a, {Color? wallpaper}) => {
  'light': BrandTheme.build(Brightness.light, accent: a, wallpaper: wallpaper),
  'dark': BrandTheme.build(Brightness.dark, accent: a, wallpaper: wallpaper),
  'amoled': BrandTheme.build(Brightness.dark, amoled: true, accent: a, wallpaper: wallpaper),
};

void _checkAA(String name, ThemeData t) {
  final s = t.colorScheme;
  void aa(String what, Color fg, Color bg) =>
      expect(contrastRatio(fg, bg), greaterThanOrEqualTo(minContrast), reason: '$name: $what');
  aa('onPrimary on primary (filled buttons, step numbers)', s.onPrimary, s.primary);
  expect(s.onPrimary, anyOf(Brand.charcoal, Colors.white), reason: '$name: Charcoal or white only');
  aa('onPrimaryContainer on primaryContainer (section icons, art)', s.onPrimaryContainer, s.primaryContainer);
  aa('onSecondaryContainer on secondaryContainer (chips)', s.onSecondaryContainer, s.secondaryContainer);
  aa('body text on the background', s.onSurface, t.scaffoldBackgroundColor);
  final textAccent = t.textButtonTheme.style!.foregroundColor!.resolve({})!;
  aa('text buttons on the background', textAccent, t.scaffoldBackgroundColor);
  aa('text buttons on cards', textAccent, t.cardTheme.color!);
}

void main() {
  for (final a in Accent.values) {
    for (final MapEntry(key: theme, value: t) in _themes(a).entries) {
      test('${a.label} × $theme meets WCAG AA', () => _checkAA('${a.name}/$theme', t));
    }
  }

  // Wallpaper colours can be anything: mid-tones are nudged until they pass.
  for (final wall in const [
    Color(0xFF808080),
    Color(0xFF6750A4),
    Color(0xFF0091EA),
    Color(0xFFFFEB3B),
    Color(0xFF00C853),
  ]) {
    test('wallpaper ${wall.toARGB32().toRadixString(16)} meets WCAG AA in every theme', () {
      _themes(Accent.wallpaper, wallpaper: wall).forEach((theme, t) => _checkAA('wallpaper/$theme', t));
    });
  }

  test('Tomato stays the brand colour, with Charcoal on it', () {
    final light = BrandTheme.build(Brightness.light);
    expect(light.colorScheme.primary, Brand.tomato);
    expect(light.colorScheme.onPrimary, Brand.charcoal);
    expect(BrandTheme.build(Brightness.dark).colorScheme.primary, Brand.tomatoOnDark);
  });

  test('Wallpaper without phone colours (Android 11 and older) is Tomato', () {
    expect(BrandTheme.build(Brightness.light, accent: Accent.wallpaper).colorScheme.primary, Brand.tomato);
  });

  test('onAccent picks whichever of Charcoal and white reads better', () {
    expect(onAccent(Brand.tomato), Brand.charcoal);
    expect(onAccent(const Color(0xFF3F51B5)), Colors.white);
    expect(onAccent(const Color(0xFFF4A300)), Brand.charcoal);
  });
}
