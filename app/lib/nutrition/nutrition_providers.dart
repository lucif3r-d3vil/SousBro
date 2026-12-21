import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/db/database.dart' show NutritionMatchRow;
import '../data/recipe.dart';
import '../import/llm/ai_chain.dart';
import '../providers.dart';
import 'ai_match.dart';
import 'estimate.dart';
import 'foods.dart';
import 'resolver.dart';

/// The bundled table, loaded once.
final foodTableProvider = FutureProvider<FoodTable>((ref) => FoodTable.load());

final nutritionMatchesProvider = StreamProvider<Map<String, NutritionMatchRow>>(
  (ref) => ref.watch(databaseProvider).watchNutritionMatches(),
);

/// Null while the table or the matches are loading.
final nutritionResolverProvider = Provider<NutritionResolver?>((ref) {
  final table = ref.watch(foodTableProvider).value;
  final matches = ref.watch(nutritionMatchesProvider).value;
  if (table == null || matches == null) return null;
  return NutritionResolver(table, matches);
});

/// A shared_preferences switch with a default.
class BoolSetting extends Notifier<bool> {
  BoolSetting(this.key, this.defaultValue);
  final String key;
  final bool defaultValue;

  @override
  bool build() => ref.watch(sharedPrefsProvider).getBool(key) ?? defaultValue;

  Future<void> set(bool on) async {
    state = on;
    await ref.read(sharedPrefsProvider).setBool(key, on);
  }
}

/// Settings > "Show nutrition estimates" (default on): every nutrition view.
final showNutritionProvider = NotifierProvider<BoolSetting, bool>(() => BoolSetting('show_nutrition', true));

/// Settings > "kcal on recipe cards" (default on; only with nutrition shown).
final showKcalOnCardsProvider = NotifierProvider<BoolSetting, bool>(() => BoolSetting('show_kcal_on_cards', true));

/// Settings > "Match unknown ingredients with AI" (default on; free models only, as imports).
final nutritionAiMatchProvider = NotifierProvider<BoolSetting, bool>(() => BoolSetting('nutrition_ai_match', true));

final nutritionMatcherProvider = Provider<NutritionMatcher>(
  (ref) =>
      NutritionMatcher(loadChain: () => loadAiChain(ref.read(aiSettingsStoreProvider), ref.read(apiKeyStoreProvider))),
);

/// Runs the AI match for one recipe at a time, at most once per recipe per app run: when its
/// nutrition is first shown, or right after it's imported. Never over all recipes.
class AiMatchRunner {
  AiMatchRunner(this.ref);
  final Ref ref;
  final _tried = <String>{};

  Future<void> run(Recipe r) async {
    if (!ref.read(showNutritionProvider) || !ref.read(nutritionAiMatchProvider)) return;
    if (!_tried.add(r.id)) return;
    try {
      await _run(r);
    } catch (_) {
      // Best effort: the estimate works without it, and the user can pick matches by hand.
    }
  }

  Future<void> _run(Recipe r) async {
    final table = await ref.read(foodTableProvider.future);
    final db = ref.read(databaseProvider);
    final names = [for (final g in r.ingredientGroups) ...g.items.map((i) => i.item)];
    final stored = await db.nutritionMatchesFor(names.map(nutritionKey));
    final unmatched = NutritionResolver(table, stored).unmatchedNames(r);
    final items = matchItems(table, unmatched);
    if (items.isEmpty) return;
    final outcome = await ref.read(nutritionMatcherProvider).match(items);
    if (outcome is Matched) {
      for (final e in outcome.matches.entries) {
        await db.setNutritionMatch(e.key, e.value, source: 'ai');
      }
    }
  }
}

final _ingredientsByRecipeProvider = StreamProvider<Map<String, ({double? servings, List<Ingredient> items})>>(
  (ref) => ref.watch(databaseProvider).watchIngredientsByRecipe(),
);

/// A light recipe with just what an estimate needs.
Recipe estimateRecipeFor(String id, ({double? servings, List<Ingredient> items}) data) => Recipe(
  id: id,
  title: '',
  servings: data.servings,
  ingredientGroups: [IngredientGroup(items: data.items)],
  createdAt: DateTime.utc(2000),
  updatedAt: DateTime.utc(2000),
);

/// Every live recipe's estimate at scale 1, by id (empty while loading or with nutrition off).
/// Recipes are matched offline and with stored matches only: no AI call from here.
final recipeEstimatesProvider = Provider<Map<String, RecipeEstimate>>((ref) {
  if (!ref.watch(showNutritionProvider)) return const {};
  final resolver = ref.watch(nutritionResolverProvider);
  final data = ref.watch(_ingredientsByRecipeProvider).value;
  if (resolver == null || data == null) return const {};
  return {for (final e in data.entries) e.key: resolver.estimate(estimateRecipeFor(e.key, e.value))};
});

final aiMatchRunnerProvider = Provider<AiMatchRunner>(AiMatchRunner.new);
