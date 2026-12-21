import '../data/recipe.dart';

/// Scaling is display-only: these return new objects and never touch the stored recipe.
const minScale = 0.5;
const maxScale = 10.0;

/// Multipliers offered when a recipe has no servings.
const multiplierSteps = [0.5, 1.0, 1.5, 2.0, 3.0, 4.0, 5.0, 6.0, 8.0, 10.0];

final _toTaste = RegExp(
  r'to taste|as needed|as required|as per taste|स्वादानुसार|स्वाद अनुसार|आवश्यकतानुसार|चवीनुसार|आवडीनुसार',
  caseSensitive: false,
);

/// "Salt, to taste" and the like: never scaled, whatever quantity it has.
bool isToTaste(Ingredient i) => _toTaste.hasMatch('${i.raw} ${i.item} ${i.note ?? ''}');

const _niceFractions = [0.0, 1 / 8, 1 / 4, 1 / 3, 1 / 2, 2 / 3, 3 / 4, 1.0];

/// Rounds a scaled amount so it reads well: the nearest ⅛ ¼ ⅓ ½ ⅔ ¾ below 10, whole numbers
/// from 10, steps of 5 from 100. Tiny amounts keep two decimals instead of becoming 0.
double roundNice(double q) {
  if (q <= 0) return q;
  if (q >= 100) return (q / 5).round() * 5.0;
  if (q >= 10) return q.roundToDouble();
  if (q < 1 / 8) return (q * 100).round() / 100;
  final whole = q.floorToDouble();
  final frac = q - whole;
  var best = _niceFractions.first;
  for (final f in _niceFractions) {
    if ((frac - f).abs() < (frac - best).abs()) best = f;
  }
  return whole + best;
}

Ingredient scaleIngredient(Ingredient i, double factor) {
  if (factor == 1 || i.quantity == null || isToTaste(i)) return i;
  return Ingredient(
    raw: i.raw,
    quantity: roundNice(i.quantity! * factor),
    quantityMax: i.quantityMax == null ? null : roundNice(i.quantityMax! * factor),
    unit: i.unit,
    item: i.item,
    note: i.note,
  );
}

/// The servings the stepper walks through for a recipe that serves [base]: ½× and 10× at the
/// ends, whole servings in between, and [base] itself.
List<double> servingSteps(double base) {
  final lo = base * minScale, hi = base * maxScale;
  final steps = <double>{lo, base, hi};
  for (var n = lo.ceil(); n <= hi.floor(); n++) {
    if (n > 0) steps.add(n.toDouble());
  }
  return steps.toList()..sort();
}

/// The next step up (+1) or down (-1) from [current], clamped to the ends.
double stepFrom(List<double> steps, double current, int direction) {
  if (direction > 0) return steps.firstWhere((s) => s > current + 1e-9, orElse: () => steps.last);
  return steps.lastWhere((s) => s < current - 1e-9, orElse: () => steps.first);
}
