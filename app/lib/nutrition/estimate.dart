/// Nutrition estimates: ingredient lines to grams, grams to kcal and macros, with coverage.
/// Pure Dart, no I/O. Always an estimate: the UI says so and shows the coverage.
library;

import '../cook/scale.dart' show isToTaste;
import '../data/recipe.dart';
import 'foods.dart';

/// Below this share of counted ingredients no value is shown ("Not enough data").
const minCoverage = 0.5;

const _gPer = {'mg': 0.001, 'g': 1.0, 'kg': 1000.0, 'oz': 28.3495, 'lb': 453.592};

/// ml per unit. Indian measures use common kitchen sizes: a katori is about 150 ml, a bowl or a
/// glass about 250 ml, a plain "spoon" a tablespoon.
const mlPerUnit = {
  'ml': 1.0,
  'cl': 10.0,
  'dl': 100.0,
  'l': 1000.0,
  'tsp': 4.92892,
  'tbsp': 14.7868,
  'spoon': 14.7868,
  'cup': 236.588,
  'fl oz': 29.5735,
  'pint': 473.176,
  'quart': 946.353,
  'gallon': 3785.41,
  'katori': 150.0,
  'bowl': 250.0,
  'glass': 250.0,
  'splash': 15.0,
};

/// Amounts too small to count: these lines weigh 0 g and leave the coverage alone.
const negligibleUnits = {'pinch', 'dash', 'drop'};

/// Grams when the food has no own weight for the unit.
const _defaultPieceGrams = {'can': 400.0, 'handful': 25.0};

final _sizeWord = RegExp(r'\b(extra[- ]large|large|big|jumbo|medium|small|extra[- ]small)\b', caseSensitive: false);
final _weightInNote = RegExp(r'(\d+(?:\.\d+)?)\s*(g|gm|gms|grams?|kg|oz|ounces?|ml|lb)\b', caseSensitive: false);

/// Lines that say what an amount is for, not how much: "oil for frying", "mint for garnish".
final _usePhrase = RegExp(
  r'\b(for (?:deep[- ]?)?frying|for greasing|for garnish(?:ing)?|for serving|for tempering|for dusting|for brushing|to serve|as needed|as required)\b',
  caseSensitive: false,
);

enum LineStatus {
  /// Matched and weighed.
  counted,

  /// A pinch or a dash: 0 g, left out of the coverage.
  negligible,

  /// "Salt, to taste", "oil for frying": left out of the coverage, listed.
  toTaste,

  /// Strained out or taken out before eating (tea leaves, whole spices): 0 g, listed, left out
  /// of the coverage.
  removed,

  /// No food matches the name.
  unmatched,

  /// Matched, but no amount, or a unit this food can't be weighed in.
  noAmount,
}

class LineEstimate {
  const LineEstimate(this.ingredient, this.status, {this.food, this.grams = 0, this.macros = Macros.zero});

  final Ingredient ingredient;
  final LineStatus status;
  final Food? food;
  final double grams;
  final Macros macros;

  /// Counts towards the coverage's "of N".
  bool get inCoverage =>
      status != LineStatus.negligible && status != LineStatus.toTaste && status != LineStatus.removed;
}

class RecipeEstimate {
  const RecipeEstimate({required this.lines, required this.total, required this.servings});

  final List<LineEstimate> lines;

  /// The whole recipe (at the scale it was computed for).
  final Macros total;

  /// Servings at that scale, or null when the recipe has none.
  final double? servings;

  int get counted => lines.where((l) => l.status == LineStatus.counted).length;
  int get considered => lines.where((l) => l.inCoverage).length;
  double get coverage => considered == 0 ? 0 : counted / considered;

  /// False below [minCoverage]: show "Not enough data", never a number.
  bool get enough => considered > 0 && coverage >= minCoverage;

  Macros? get perServing => servings == null || servings! <= 0 ? null : total * (1 / servings!);

  /// "Estimate · based on 9 of 11 ingredients".
  String get coverageLabel => 'Estimate · based on $counted of $considered ingredients';

  /// Lines left out and why, for the card.
  List<LineEstimate> get skipped => [for (final l in lines) if (l.status != LineStatus.counted) l];
}

/// Grams in [i] of [food] (at scale 1), or null when it can't be weighed. Ranges use the lower
/// bound. [negligibleUnits] weigh 0.
double? gramsOf(Ingredient i, Food food) {
  final unit = i.unit;
  if (unit != null && negligibleUnits.contains(unit)) return 0;
  final q = i.quantity ?? (unit == 'handful' || unit == 'splash' ? 1.0 : null);
  if (q == null) return null;
  if (unit != null && _gPer.containsKey(unit)) return q * _gPer[unit]!;
  if (unit != null && mlPerUnit.containsKey(unit)) {
    final d = food.gramsPerMl;
    return d == null ? null : q * mlPerUnit[unit]! * d;
  }
  // Pieces. "1 (400 g) can tomatoes": a weight in the note wins.
  final noted = _noteWeight(i.note, food);
  if (noted != null) return q * noted;
  final per = _pieceGrams(food, unit, '${i.note ?? ''} ${i.raw}');
  return per == null ? null : q * per;
}

double? _noteWeight(String? note, Food food) {
  if (note == null) return null;
  final m = _weightInNote.firstMatch(note);
  if (m == null) return null;
  final v = double.parse(m[1]!);
  final u = m[2]!.toLowerCase();
  if (u.startsWith('g')) return v;
  if (u == 'kg') return v * 1000;
  if (u == 'lb') return v * 453.592;
  if (u.startsWith('o')) return v * 28.3495;
  return food.gramsPerMl == null ? null : v * food.gramsPerMl!; // ml
}

double? _pieceGrams(Food food, String? unit, String text) {
  final p = food.pieces;
  if (unit == null || unit == 'piece') {
    final size = _sizeWord.firstMatch(text)?[1]?.toLowerCase();
    final bySize = switch (size) {
      null => null,
      'big' || 'jumbo' || 'large' || 'extra large' || 'extra-large' => p['large'],
      'small' || 'extra small' || 'extra-small' => p['small'],
      _ => p['medium'],
    };
    return bySize ?? p['piece'] ?? p['medium'] ?? p['large'] ?? p['small'];
  }
  return p[unit] ?? _defaultPieceGrams[unit];
}

/// Estimates [r] scaled by [factor] (the stepper's factor; 1 = as written). [matchFor] gives
/// the food for an ingredient line, or null when none matches.
RecipeEstimate estimateRecipe(Recipe r, Food? Function(Ingredient) matchFor, {double factor = 1}) {
  final lines = <LineEstimate>[];
  var total = Macros.zero;
  for (final g in r.ingredientGroups) {
    for (final i in g.items) {
      final line = estimateLine(i, matchFor(i), factor: factor);
      lines.add(line);
      total = total + line.macros;
    }
  }
  return RecipeEstimate(lines: lines, total: total, servings: r.servings == null ? null : r.servings! * factor);
}

LineEstimate estimateLine(Ingredient i, Food? food, {double factor = 1}) {
  if (isToTaste(i) || (i.quantity == null && _usePhrase.hasMatch('${i.raw} ${i.note ?? ''}'))) return LineEstimate(i, LineStatus.toTaste, food: food);
  if (i.unit != null && negligibleUnits.contains(i.unit)) return LineEstimate(i, LineStatus.negligible, food: food);
  if (food == null) return LineEstimate(i, LineStatus.unmatched);
  if (isRemoved(i, food)) return LineEstimate(i, LineStatus.removed, food: food);
  final grams = gramsOf(i, food);
  if (grams == null) return LineEstimate(i, LineStatus.noAmount, food: food);
  final g = grams * factor;
  return LineEstimate(i, LineStatus.counted, food: food, grams: g, macros: food.per100g * (g / 100));
}

final _whole = RegExp(r'\bwhole\b', caseSensitive: false);

/// Whether [i] of [food] is not eaten: tea leaves always, whole spices when the line says "whole".
bool isRemoved(Ingredient i, Food food) => switch (food.removed) {
  'always' => true,
  'whole' => _whole.hasMatch('${i.raw} ${i.item} ${i.note ?? ''}'),
  _ => false,
};

/// Share of energy from protein, carbohydrate and fat (4/4/9 kcal per gram), each 0..1; all
/// zero when there is no energy.
({double protein, double carbs, double fat}) macroSplit(Macros m) {
  final p = m.protein * 4, c = m.carbs * 4, f = m.fat * 9;
  final sum = p + c + f;
  if (sum <= 0) return (protein: 0, carbs: 0, fat: 0);
  return (protein: p / sum, carbs: c / sum, fat: f / sum);
}
