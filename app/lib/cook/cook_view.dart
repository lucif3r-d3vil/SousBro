import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../data/recipe.dart';
import '../providers.dart';
import 'scale.dart';
import 'units.dart';

const unitSystemKey = 'unit_system';

/// Metric / US / as written. Remembered across recipes.
class UnitSystemController extends Notifier<UnitSystem> {
  @override
  UnitSystem build() {
    final name = ref.read(sharedPrefsProvider).getString(unitSystemKey);
    return UnitSystem.values.where((u) => u.name == name).firstOrNull ?? UnitSystem.original;
  }

  void set(UnitSystem system) {
    state = system;
    ref.read(sharedPrefsProvider).setString(unitSystemKey, system.name);
  }
}

final unitSystemProvider = NotifierProvider<UnitSystemController, UnitSystem>(UnitSystemController.new);

/// The scale factor for one recipe, shared by its page and cook mode. Starts at 1× each time
/// the recipe is opened.
class RecipeScaleController extends Notifier<double> {
  RecipeScaleController(this.recipeId);
  final String recipeId;

  @override
  double build() => 1;

  void set(double factor) => state = factor.clamp(minScale, maxScale);
}

final recipeScaleProvider = NotifierProvider.autoDispose.family<RecipeScaleController, double, String>(
  RecipeScaleController.new,
);

/// The recipe as shown: amounts scaled and converted, temperatures rewritten (servings are
/// shown by the stepper). Display-only: the stored recipe never changes.
Recipe presentRecipe(Recipe r, {double factor = 1, UnitSystem units = UnitSystem.original}) {
  if (factor == 1 && units == UnitSystem.original) return r;
  return r.copyWith(
    ingredientGroups: [
      for (final g in r.ingredientGroups)
        IngredientGroup(
          name: g.name,
          items: [for (final i in g.items) convertIngredient(scaleIngredient(i, factor), units)],
        ),
    ],
    steps: [for (final s in r.steps) RecipeStep(text: convertTemperatures(s.text, units), timerSec: s.timerSec)],
  );
}

/// Keeps the screen on in cook mode (tests replace it).
final keepScreenOnProvider = Provider<Future<void> Function(bool on)>(
  (ref) => (on) async {
    try {
      await WakelockPlus.toggle(enable: on);
    } on Object {
      // Not available here: cooking still works, the screen may just dim.
    }
  },
);
