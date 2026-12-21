import 'dart:math' as math;

import '../data/recipe.dart';
import 'scale.dart';

/// How amounts are shown. [original] shows them as written.
enum UnitSystem { original, metric, us }

const _gPer = {'mg': 0.001, 'g': 1.0, 'kg': 1000.0, 'oz': 28.3495, 'lb': 453.592};
const _mlPer = {
  'ml': 1.0,
  'l': 1000.0,
  'tsp': 4.92892,
  'tbsp': 14.7868,
  'fl oz': 29.5735,
  'cup': 236.588,
  'pint': 473.176,
  'quart': 946.353,
  'gallon': 3785.41,
};
const _usMass = {'oz', 'lb'};
const _usVolume = {'fl oz', 'cup', 'pint', 'quart', 'gallon'};
const _metricMass = {'mg', 'g', 'kg'};
const _metricVolume = {'ml', 'l'};

/// Converts [i] to [system]. Spoons (tsp, tbsp) read the same everywhere, so metric keeps them;
/// Indian measures (katori, pinch …) and unknown units are never converted.
Ingredient convertIngredient(Ingredient i, UnitSystem system) {
  final unit = i.unit, q = i.quantity;
  if (system == UnitSystem.original || unit == null || q == null) return i;
  final Map<String, double> per;
  final String Function(double base) pick;
  if (system == UnitSystem.metric && _usMass.contains(unit)) {
    (per, pick) = (_gPer, (g) => g >= 1000 ? 'kg' : 'g');
  } else if (system == UnitSystem.metric && _usVolume.contains(unit)) {
    (per, pick) = (_mlPer, (ml) => ml >= 1000 ? 'l' : 'ml');
  } else if (system == UnitSystem.us && _metricMass.contains(unit)) {
    (per, pick) = (_gPer, (g) => g >= 16 * _gPer['oz']! ? 'lb' : 'oz');
  } else if (system == UnitSystem.us && _metricVolume.contains(unit)) {
    (per, pick) = (_mlPer, (ml) => ml < _mlPer['tbsp']! ? 'tsp' : (ml < _mlPer['cup']! / 4 ? 'tbsp' : 'cup'));
  } else {
    return i;
  }
  // The lower bound picks the unit; a range's upper bound uses the same one.
  final newUnit = pick(q * per[unit]!);
  double conv(double v) => _roundFor(newUnit, v * per[unit]! / per[newUnit]!);
  return Ingredient(
    raw: i.raw,
    quantity: conv(q),
    quantityMax: i.quantityMax == null ? null : conv(i.quantityMax!),
    unit: newUnit,
    item: i.item,
    note: i.note,
  );
}

/// Metric g/ml round to whole numbers (steps of 5 from 100), kg and l to one decimal, US units
/// to nice fractions.
double _roundFor(String unit, double v) {
  if (unit == 'g' || unit == 'ml') return v < 10 ? math.max(roundNice(v), 0.5) : roundNice(v);
  if (unit == 'kg' || unit == 'l') return (v * 10).round() / 10;
  return roundNice(v);
}

final _temp = RegExp(
  r'(\d+(?:[.,]\d+)?)(?:\s*(?:-|–|to)\s*(\d+(?:[.,]\d+)?))?\s*(?:°\s*|º\s*|degrees?\s+)?(C|F|℃|℉|celsius|fahrenheit)(?![A-Za-z])',
  caseSensitive: false,
);

/// Rewrites oven and frying temperatures in step text: °F → °C for metric, °C → °F for US.
/// "180C" counts, "2 C" (no degree sign, a space) doesn't, since it may mean cups.
String convertTemperatures(String text, UnitSystem system) {
  if (system == UnitSystem.original) return text;
  return text.replaceAllMapped(_temp, (m) {
    final whole = m[0]!;
    final scale = m[3]!.toLowerCase();
    final isC = scale == 'c' || scale == '℃' || scale == 'celsius';
    final marked = whole.contains(RegExp(r'[°º℃℉]|degree', caseSensitive: false)) || scale.length > 1;
    final glued = RegExp(r'\d[CFcf]$').hasMatch(whole);
    if (!marked && !glued) return whole;
    if (isC == (system == UnitSystem.metric)) return whole;
    double conv(String s) {
      final v = double.parse(s.replaceAll(',', '.'));
      if (isC) {
        final f = v * 9 / 5 + 32;
        return f >= 300 ? (f / 25).round() * 25.0 : (f / 5).round() * 5.0;
      }
      return ((v - 32) * 5 / 9 / 5).round() * 5.0;
    }

    String fmt(double v) => v.toStringAsFixed(0);
    final unit = isC ? '°F' : '°C';
    final lo = fmt(conv(m[1]!));
    return m[2] == null ? '$lo$unit' : '$lo–${fmt(conv(m[2]!))}$unit';
  });
}
