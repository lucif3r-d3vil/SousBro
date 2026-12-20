import '../data/recipe.dart';

const _fractions = [(0.25, '¼'), (0.5, '½'), (0.75, '¾'), (0.333, '⅓'), (0.667, '⅔'), (0.125, '⅛')];

/// 1.5 -> "1½", 2.0 -> "2", 0.333 -> "⅓", 1.2 -> "1.2".
String formatQuantity(double q) {
  if ((q - q.round()).abs() < 0.01) return '${q.round()}';
  final whole = q.truncate();
  final frac = q - whole;
  for (final (value, glyph) in _fractions) {
    if ((frac - value).abs() < 0.02) return whole == 0 ? glyph : '$whole$glyph';
  }
  return q.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
}

/// "2–3 clove garlic"; falls back to `raw` when nothing was parsed.
String ingredientText(Ingredient i) {
  if (i.item.trim().isEmpty) return i.raw;
  if (i.quantity == null && i.unit == null && i.item == i.raw) return i.raw;
  final qty = switch ((i.quantity, i.quantityMax)) {
    (final q?, final max?) => '${formatQuantity(q)}–${formatQuantity(max)}',
    (final q?, null) => formatQuantity(q),
    _ => null,
  };
  return [?qty, ?i.unit, i.item].join(' ');
}

/// Label for a recipe's source chip: platform, else the site's host.
String? sourceLabel(String? platform, String? url) {
  if (platform != null && platform.isNotEmpty) return platform;
  final host = url == null ? null : Uri.tryParse(url)?.host;
  return (host == null || host.isEmpty) ? null : host.replaceFirst('www.', '');
}
