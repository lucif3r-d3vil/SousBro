import 'package:flutter/material.dart';

import 'brand.dart';

/// Settings > Appearance > Accent. Tomato is the brand colour and the default; the logo and app
/// icon stay Tomato whatever is picked here.
enum Accent {
  tomato('Tomato', Brand.tomato, Brand.tomatoOnDark),
  saffron('Saffron', Color(0xFFF4A300), Color(0xFFFFB83D)),
  herb('Herb green', Brand.herb, Color(0xFF5BBE87)),
  indigo('Indigo', Color(0xFF3F51B5), Color(0xFF9FA8FF)),
  berry('Berry', Color(0xFFB0306A), Color(0xFFF27BAF)),
  teal('Teal', Color(0xFF00796B), Color(0xFF4DD0C4)),

  /// Material You: the phone's wallpaper colours (Android 12+), else Tomato.
  wallpaper('Wallpaper colours', Brand.tomato, Brand.tomatoOnDark);

  const Accent(this.label, this.light, this.dark);
  final String label;

  /// The accent on light and on dark backgrounds.
  final Color light;
  final Color dark;

  static Accent fromName(String? name) => values.firstWhere((a) => a.name == name, orElse: () => Accent.tomato);

  Color forBrightness(Brightness b) => b == Brightness.dark ? dark : light;
}

/// WCAG AA for normal text.
const minContrast = 4.5;

/// WCAG relative-luminance contrast ratio of two opaque colours (1 to 21).
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final (hi, lo) = la > lb ? (la, lb) : (lb, la);
  return (hi + 0.05) / (lo + 0.05);
}

/// Text on an accent surface: Charcoal or white, whichever reads better.
Color onAccent(Color accent) =>
    contrastRatio(Brand.charcoal, accent) >= contrastRatio(Colors.white, accent) ? Brand.charcoal : Colors.white;

/// [color] nudged (lighter or darker, same hue) until Charcoal or white text on it meets AA,
/// and, when [against] is given, until it also reads as text on that background. Fixed
/// accents already pass; this catches wallpaper colours that land in the middle.
Color fitAccent(Color color, {Color? against}) {
  bool ok(Color c) =>
      contrastRatio(onAccent(c), c) >= minContrast && (against == null || contrastRatio(c, against) >= minContrast);
  if (ok(color)) return color;
  final hsl = HSLColor.fromColor(color);
  // On a dark background go lighter (towards Charcoal text), else darker (towards white text).
  final lighter = against != null && against.computeLuminance() < 0.2;
  for (var step = 1; step <= 50; step++) {
    final l = (hsl.lightness + (lighter ? step : -step) * 0.01).clamp(0.0, 1.0);
    final c = hsl.withLightness(l).toColor();
    if (ok(c)) return c;
  }
  return lighter ? Brand.tomatoOnDark : Brand.tomato;
}
