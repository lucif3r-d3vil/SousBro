import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/cookbook.dart';
import '../data/recipe.dart';
import '../nutrition/nutrition_providers.dart';
import '../providers.dart';
import 'smart.dart';

/// The user's cookbooks, in their order.
final cookbooksProvider = StreamProvider<List<CookbookInfo>>((ref) => ref.watch(databaseProvider).watchCookbooks());

/// One cookbook's recipes (each with when it was added), newest first.
final cookbookRecipesProvider = StreamProvider.autoDispose.family<List<RecipeSummary>, String>(
  (ref, id) => ref.watch(databaseProvider).watchRecipes(cookbookId: id),
);

/// A smart cookbook's recipes, from the whole collection.
final smartRecipesProvider = Provider.autoDispose.family<AsyncValue<List<RecipeSummary>>, SmartCookbook>((ref, s) {
  final now = DateTime.now();
  return ref
      .watch(recipesProvider(''))
      .whenData(
        (all) => [
          for (final r in all)
            if (s.matches(r, now: now)) r,
        ],
      );
});

/// The cookbooks a recipe is in.
final recipeCookbookIdsProvider = StreamProvider.autoDispose.family<Set<String>, String>(
  (ref, recipeId) => ref.watch(databaseProvider).watchCookbookIdsFor(recipeId),
);

/// A recipe's kcal for sorting: per serving, else in all; null without enough data.
final kcalLookupProvider = Provider<double? Function(String id)>((ref) {
  final estimates = ref.watch(recipeEstimatesProvider);
  return (id) {
    final e = estimates[id];
    if (e == null || !e.enough) return null;
    return e.perServing?.kcal ?? e.total.kcal;
  };
});

/// Smart cookbooks the user hid (by [SmartCookbook.id]). Backed up with the settings.
class HiddenSmartCookbooks extends Notifier<Set<String>> {
  static const key = 'hidden_smart_cookbooks';

  @override
  Set<String> build() => {...?ref.watch(sharedPrefsProvider).getStringList(key)};

  Future<void> setHidden(SmartCookbook s, bool hidden) async {
    final next = {...state};
    hidden ? next.add(s.id) : next.remove(s.id);
    state = next;
    await ref.read(sharedPrefsProvider).setStringList(key, next.toList()..sort());
  }
}

final hiddenSmartProvider = NotifierProvider<HiddenSmartCookbooks, Set<String>>(HiddenSmartCookbooks.new);

/// The smart cookbooks to show, in order.
final visibleSmartProvider = Provider<List<SmartCookbook>>((ref) {
  final hidden = ref.watch(hiddenSmartProvider);
  return [
    for (final s in SmartCookbook.values)
      if (!hidden.contains(s.id)) s,
  ];
});
