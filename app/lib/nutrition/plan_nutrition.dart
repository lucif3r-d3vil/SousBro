import '../plan/meal_plan.dart';
import 'estimate.dart';
import 'foods.dart';

/// An entry's estimate: its recipe's whole-recipe total at the entry's scale ([PlanEntry.factor]).
/// Null for notes and recipes without enough data.
Macros? entryMacros(PlanEntry e, Map<String, RecipeEstimate> estimates) {
  final est = e.recipeId == null ? null : estimates[e.recipeId];
  if (est == null || !est.enough) return null;
  return est.total * e.factor;
}

class DayNutrition {
  const DayNutrition(this.total, this.counted, this.recipes);

  final Macros total;

  /// Recipe entries in [total], out of [recipes] recipe entries that day.
  final int counted;
  final int recipes;
}

/// A day's total over the recipe entries that have an estimate. Notes don't count.
DayNutrition dayNutrition(Iterable<PlanEntry> entries, Map<String, RecipeEstimate> estimates) {
  var total = Macros.zero;
  var counted = 0, recipes = 0;
  for (final e in entries) {
    if (!e.isRecipe) continue;
    recipes++;
    final m = entryMacros(e, estimates);
    if (m == null) continue;
    counted++;
    total = total + m;
  }
  return DayNutrition(total, counted, recipes);
}
