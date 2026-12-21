import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/import/ingredients.dart';
import 'package:sousbro/nutrition/foods.dart';
import 'package:sousbro/nutrition/nutrition_providers.dart';
import 'package:sousbro/providers.dart';
import 'package:sousbro/ui/nutrition_ui.dart';

final _table = FoodTable.parse(File('assets/nutrition/foods.json').readAsStringSync());

Recipe _recipe(List<String> lines) => Recipe(
  id: 'r',
  title: 'Paneer bhurji',
  servings: 2,
  ingredientGroups: [IngredientGroup(items: [for (final l in lines) parseIngredient(l)])],
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

Future<void> _pump(WidgetTester tester, Recipe r, {Map<String, Object> prefs = const {}, double factor = 1}) async {
  // No AI in widget tests: the runner returns before it reads any key.
  SharedPreferences.setMockInitialValues({'nutrition_ai_match': false, ...prefs});
  final p = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPrefsProvider.overrideWithValue(p),
        foodTableProvider.overrideWith((ref) async => _table),
        nutritionMatchesProvider.overrideWith((ref) => Stream.value(const {})),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: NutritionCard(recipe: r, factor: factor)),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('per serving and whole recipe, labelled as an estimate with coverage', (tester) async {
    final r = _recipe(['200 g paneer', '1 medium onion', 'Salt to taste', '1 tsp kokum']);
    await _pump(tester, r);
    final per = (_table.byId('paneer')!.per100g * 2 + _table.byId('onion')!.per100g * 1.1).kcal / 2;
    expect(find.text('${formatKcal(per)} kcal per serving'), findsOneWidget);
    expect(find.text('Estimate · based on 2 of 3 ingredients'), findsOneWidget);

    await tester.tap(find.text('Recipe'));
    await tester.pumpAndSettle();
    expect(find.text('${formatKcal(per * 2)} kcal whole recipe'), findsOneWidget);

    await tester.tap(find.text('Estimate · based on 2 of 3 ingredients'));
    await tester.pumpAndSettle();
    expect(find.text('paneer (matched to: cheese, paneer)'), findsOneWidget);
    expect(find.text('No match: not counted'), findsOneWidget);
    expect(find.text('No amount (to taste): not counted'), findsOneWidget);
  });

  testWidgets('the stepper scales the whole recipe, not the serving', (tester) async {
    final r = _recipe(['200 g paneer']);
    await _pump(tester, r, factor: 2);
    final per = _table.byId('paneer')!.per100g.kcal;
    expect(find.text('${formatKcal(per)} kcal per serving'), findsOneWidget);
    await tester.tap(find.text('Recipe'));
    await tester.pumpAndSettle();
    expect(find.text('${formatKcal(per * 4)} kcal whole recipe'), findsOneWidget);
  });

  testWidgets('under 50% coverage: "Not enough data", never a number', (tester) async {
    await _pump(tester, _recipe(['200 g paneer', '1 tsp kokum', '2 tbsp mystery paste']));
    expect(find.text('Not enough data'), findsOneWidget);
    expect(find.textContaining('kcal per serving'), findsNothing);
    expect(find.text('Estimate · based on 1 of 3 ingredients'), findsOneWidget);
  });

  testWidgets('hidden when "Show nutrition estimates" is off', (tester) async {
    await _pump(tester, _recipe(['200 g paneer']), prefs: {'show_nutrition': false});
    expect(find.textContaining('kcal'), findsNothing);
    expect(find.text('Nutrition'), findsNothing);
  });
}
