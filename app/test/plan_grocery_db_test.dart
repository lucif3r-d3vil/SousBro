import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/data/db/database.dart';
import 'package:sousbro/data/db/plan_queries.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/grocery/aisles.dart';
import 'package:sousbro/grocery/grocery_list.dart';
import 'package:sousbro/import/ingredients.dart';
import 'package:sousbro/plan/meal_plan.dart';

final _at = DateTime.utc(2026, 12, 1);

Recipe _recipe(String id, List<String> lines, {double? servings = 4}) => Recipe(
  id: id,
  title: 'Recipe $id',
  servings: servings,
  ingredientGroups: [
    IngredientGroup(items: [for (final l in lines) parseIngredient(l)]),
  ],
  createdAt: _at,
  updatedAt: _at,
);

void main() {
  late AppDatabase db;
  const mon = '2026-12-21', sun = '2026-12-27';

  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db.saveRecipe(_recipe('dal', ['1 cup toor dal', '2 tomatoes', 'Salt to taste']));
    await db.saveRecipe(_recipe('poha', ['2 cups poha', '1 onion']));
  });
  tearDown(() => db.close());

  Future<List<PlanEntry>> week() => db.watchPlan(mon, sun).first;

  group('meal plan', () {
    test('recipe and free-text entries, ordered by day and slot', () async {
      await db.addPlanEntry(day: '2026-12-22', slot: MealSlot.breakfast, recipeId: 'poha');
      await db.addPlanEntry(day: mon, slot: MealSlot.dinner, recipeId: 'dal', servings: 6);
      await db.addPlanEntry(day: mon, slot: MealSlot.lunch, note: 'Leftovers');
      await db.addPlanEntry(day: '2026-12-28', slot: MealSlot.lunch, note: 'Next week');
      final entries = await week();
      expect(
        [for (final e in entries) (e.day, e.slot, e.title)],
        [
          (mon, MealSlot.lunch, 'Leftovers'),
          (mon, MealSlot.dinner, 'Recipe dal'),
          ('2026-12-22', MealSlot.breakfast, 'Recipe poha'),
        ],
      );
      expect(entries[1].factor, 1.5);
    });

    test('move and copy; servings stay with the entry', () async {
      final id = await db.addPlanEntry(day: mon, slot: MealSlot.dinner, recipeId: 'dal', servings: 2);
      await db.copyPlanEntry(id, day: '2026-12-23', slot: MealSlot.lunch);
      await db.movePlanEntry(id, day: '2026-12-24', slot: MealSlot.snack);
      final entries = await week();
      expect(
        [for (final e in entries) (e.day, e.slot, e.servings)],
        [('2026-12-23', MealSlot.lunch, 2.0), ('2026-12-24', MealSlot.snack, 2.0)],
      );
    });

    test('clear a day or a week', () async {
      await db.addPlanEntry(day: mon, slot: MealSlot.dinner, recipeId: 'dal');
      await db.addPlanEntry(day: '2026-12-22', slot: MealSlot.dinner, recipeId: 'dal');
      await db.addPlanEntry(day: '2026-12-28', slot: MealSlot.dinner, recipeId: 'dal');
      expect(await db.clearPlan(mon, mon), 1);
      expect((await week()).single.day, '2026-12-22');
      expect(await db.clearPlan(mon, sun), 1);
      expect(await db.watchPlan('2026-12-28', '2026-12-28').first, hasLength(1));
    });

    test('a deleted recipe leaves the plan; Undo brings it back; purge removes it', () async {
      await db.addPlanEntry(day: mon, slot: MealSlot.dinner, recipeId: 'dal');
      await db.addPlanEntry(day: mon, slot: MealSlot.lunch, note: 'Eat out');
      await db.setDeleted('dal', DateTime.utc(2026, 12, 1));
      expect((await week()).map((e) => e.title), ['Eat out']);
      expect(await db.groceryInputsForPlan(mon, sun), isEmpty);
      await db.setDeleted('dal', null);
      expect(await week(), hasLength(2));
      await db.setDeleted('dal', DateTime.utc(2026, 1, 1));
      await db.purgeDeleted(DateTime.utc(2026, 2, 1));
      expect(await db.select(db.mealPlanEntries).get(), hasLength(1), reason: 'the row goes with the recipe');
    });
  });

  group('grocery list', () {
    Future<void> generate() async {
      final inputs = await db.groceryInputsForPlan(mon, sun);
      await db.replaceGenerated(buildGroceryList(inputs, overrides: await db.aisleOverrideMap()));
    }

    test("this week's plan, scaled by each entry's servings", () async {
      await db.addPlanEntry(day: mon, slot: MealSlot.dinner, recipeId: 'dal', servings: 8);
      await db.addPlanEntry(day: '2026-12-22', slot: MealSlot.breakfast, recipeId: 'poha');
      await db.addPlanEntry(day: '2026-12-22', slot: MealSlot.lunch, note: 'Leftovers');
      await generate();
      final items = {for (final i in await db.watchGrocery().first) i.key: i.amount};
      expect(items, {'tomato': '4', 'onion': '1', 'toor dal': '2 cup', 'poha': '2 cup'});
    });

    test('regenerating keeps ticks of items still on the list; manual items stay', () async {
      await db.addPlanEntry(day: mon, slot: MealSlot.dinner, recipeId: 'dal');
      await generate();
      await db.addManualGroceryItem('Dish soap', amount: '1');
      var items = await db.watchGrocery().first;
      for (final i in items.where((i) => i.key == 'tomato' || i.key == 'toor dal' || i.manual)) {
        await db.setGroceryChecked(i.id, true);
      }
      await db.addPlanEntry(day: mon, slot: MealSlot.lunch, recipeId: 'poha');
      await db.clearPlan(mon, mon);
      await db.addPlanEntry(day: mon, slot: MealSlot.dinner, recipeId: 'poha');
      await db.addPlanEntry(day: mon, slot: MealSlot.lunch, recipeId: 'dal', servings: 8);
      await generate();
      items = await db.watchGrocery().first;
      expect(
        {for (final i in items) i.key: (i.checked, i.manual)},
        {
          'tomato': (true, false),
          'onion': (false, false),
          'dish soap': (true, true),
          'toor dal': (true, false),
          'poha': (false, false),
        },
      );
      expect(items.firstWhere((i) => i.key == 'toor dal').amount, '2 cup', reason: 'new amounts, old tick');
    });

    test('moving an item to another aisle is remembered, and a moved item starts unticked', () async {
      await db.addPlanEntry(day: mon, slot: MealSlot.dinner, recipeId: 'dal');
      await generate();
      final tomato = (await db.watchGrocery().first).firstWhere((i) => i.key == 'tomato');
      expect(tomato.aisle, Aisle.vegetablesFruit);
      await db.setGroceryChecked(tomato.id, true);
      await db.moveGroceryItem(tomato, Aisle.other);
      await db.clearGrocery();
      await generate();
      final again = (await db.watchGrocery().first).firstWhere((i) => i.key == 'tomato');
      expect((again.aisle, again.checked), (Aisle.other, false));
      await db.addManualGroceryItem('Tomatoes');
      expect((await db.watchGrocery().first).where((i) => i.manual).single.aisle, Aisle.other);
    });

    test('tick, clear ticked, delete', () async {
      await db.addManualGroceryItem('Paneer', amount: '200 g');
      await db.addManualGroceryItem('Jeera');
      final items = await db.watchGrocery().first;
      expect({for (final i in items) i.name: i.aisle}, {'Paneer': Aisle.dairy, 'Jeera': Aisle.spicesMasalas});
      await db.setGroceryChecked(items.first.id, true);
      expect(await db.clearCheckedGrocery(), 1);
      await db.deleteGroceryItem((await db.watchGrocery().first).single.id);
      expect(await db.watchGrocery().first, isEmpty);
    });
  });
}
