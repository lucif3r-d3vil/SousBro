import '../data/db/database.dart' show NutritionMatchRow;
import '../data/recipe.dart';
import 'estimate.dart';
import 'foods.dart';

/// Where a line's food came from.
enum MatchSource { user, offline, ai, none }

/// Which food an ingredient means: the user's choice, then the offline map, then a cached AI
/// pick. A user choice of "no match" (food id null) wins too.
class NutritionResolver {
  NutritionResolver(this.table, this.matches);

  final FoodTable table;

  /// Stored matches by nutrition key.
  final Map<String, NutritionMatchRow> matches;

  (Food?, MatchSource) resolve(String item) {
    final key = nutritionKey(item);
    final stored = matches[key];
    if (stored != null && stored.source == 'user') {
      final f = stored.foodId == null ? null : table.byId(stored.foodId!);
      return (f, f == null ? MatchSource.none : MatchSource.user);
    }
    final offline = table.match(item);
    if (offline != null) return (offline, MatchSource.offline);
    final ai = stored?.foodId == null ? null : table.byId(stored!.foodId!);
    return (ai, ai == null ? MatchSource.none : MatchSource.ai);
  }

  /// The name to match for [i]. "4 whole cloves" parses as unit clove, item "whole": with no
  /// food of its own, a line counted in cloves means the spice.
  String nameFor(Ingredient i) {
    if (i.unit == 'clove' && resolve(i.item).$1 == null) return 'clove';
    return i.item;
  }

  Food? foodFor(Ingredient i) => resolve(nameFor(i)).$1;

  RecipeEstimate estimate(Recipe r, {double factor = 1}) => estimateRecipe(r, foodFor, factor: factor);

  /// Names in [r] worth asking the AI about: unmatched, never asked before, with an amount
  /// that counts (not "to taste", not a pinch).
  List<String> unmatchedNames(Recipe r) => [
    for (final l in estimateRecipe(r, foodFor).lines)
      if (l.status == LineStatus.unmatched && !matches.containsKey(nutritionKey(nameFor(l.ingredient))))
        nameFor(l.ingredient),
  ];
}
