import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../grocery/aisles.dart';
import '../../grocery/grocery_list.dart';
import '../../grocery/grocery_names.dart';
import '../../plan/meal_plan.dart';
import '../recipe.dart';
import 'database.dart';

const _uuid = Uuid();

/// Meal plan and grocery list queries. Both are local-only and never part of the Recipe JSON.
extension PlanQueries on AppDatabase {
  /// Entries from [fromDay] to [toDay] (inclusive, `yyyy-MM-dd`), by day, slot and position.
  /// Entries of soft-deleted recipes are left out.
  Stream<List<PlanEntry>> watchPlan(String fromDay, String toDay) =>
      customSelect(
        'SELECT e.id, e.day, e.slot, e.position, e.recipe_id, e.note, e.servings, '
        'r.title AS recipe_title, r.servings AS recipe_servings '
        'FROM meal_plan_entries e LEFT JOIN recipes r ON r.id = e.recipe_id '
        'WHERE e.day BETWEEN ? AND ? AND (e.recipe_id IS NULL OR r.deleted_at IS NULL) '
        'ORDER BY e.day, e.position',
        variables: [Variable.withString(fromDay), Variable.withString(toDay)],
        readsFrom: {mealPlanEntries, recipes},
      ).watch().map(
        (rows) =>
            [
              for (final row in rows)
                PlanEntry(
                  id: row.read<String>('id'),
                  day: row.read<String>('day'),
                  slot: MealSlot.parse(row.read<String>('slot')),
                  position: row.read<int>('position'),
                  recipeId: row.readNullable<String>('recipe_id'),
                  recipeTitle: row.readNullable<String>('recipe_title'),
                  recipeServings: row.readNullable<double>('recipe_servings'),
                  note: row.readNullable<String>('note'),
                  servings: row.readNullable<double>('servings'),
                ),
            ]..sort((a, b) {
              final byDay = a.day.compareTo(b.day);
              if (byDay != 0) return byDay;
              final bySlot = a.slot.index.compareTo(b.slot.index);
              return bySlot != 0 ? bySlot : a.position.compareTo(b.position);
            }),
      );

  Future<int> _nextPosition(String day, MealSlot slot) async {
    final max = mealPlanEntries.position.max();
    final row =
        await (selectOnly(mealPlanEntries)
              ..addColumns([max])
              ..where(mealPlanEntries.day.equals(day) & mealPlanEntries.slot.equals(slot.name)))
            .getSingle();
    return (row.read(max) ?? -1) + 1;
  }

  /// Adds a recipe ([recipeId]) or a free-text entry ([note]) at the end of a slot.
  Future<String> addPlanEntry({
    required String day,
    required MealSlot slot,
    String? recipeId,
    String? note,
    double? servings,
  }) async {
    assert((recipeId == null) != (note == null));
    final id = _uuid.v4();
    await into(mealPlanEntries).insert(
      MealPlanEntriesCompanion.insert(
        id: id,
        day: day,
        slot: slot.name,
        position: await _nextPosition(day, slot),
        recipeId: Value(recipeId),
        note: Value(note),
        servings: Value(servings),
        createdAt: DateTime.now().toUtc(),
      ),
    );
    return id;
  }

  Future<void> setPlanServings(String id, double? servings) => (update(
    mealPlanEntries,
  )..where((e) => e.id.equals(id))).write(MealPlanEntriesCompanion(servings: Value(servings)));

  Future<void> movePlanEntry(String id, {required String day, required MealSlot slot}) async {
    final position = await _nextPosition(day, slot);
    await (update(mealPlanEntries)..where((e) => e.id.equals(id))).write(
      MealPlanEntriesCompanion(day: Value(day), slot: Value(slot.name), position: Value(position)),
    );
  }

  Future<String?> copyPlanEntry(String id, {required String day, required MealSlot slot}) async {
    final e = await (select(mealPlanEntries)..where((e) => e.id.equals(id))).getSingleOrNull();
    if (e == null) return null;
    return addPlanEntry(day: day, slot: slot, recipeId: e.recipeId, note: e.note, servings: e.servings);
  }

  Future<void> deletePlanEntry(String id) => (delete(mealPlanEntries)..where((e) => e.id.equals(id))).go();

  /// Clears every entry from [fromDay] to [toDay] (inclusive). Returns how many went.
  Future<int> clearPlan(String fromDay, String toDay) =>
      (delete(mealPlanEntries)..where((e) => e.day.isBetweenValues(fromDay, toDay))).go();

  /// The planned recipes from [fromDay] to [toDay], each scaled by its entry's servings.
  Future<List<GroceryInput>> groceryInputsForPlan(String fromDay, String toDay) async {
    final entries = await watchPlan(fromDay, toDay).first;
    final cache = <String, Future<Recipe?>>{};
    final inputs = <GroceryInput>[];
    for (final e in entries.where((e) => e.isRecipe)) {
      final r = await (cache[e.recipeId!] ??= getRecipe(e.recipeId!));
      if (r == null || r.deletedAt != null) continue;
      inputs.add(GroceryInput(r, factor: e.factor));
    }
    return inputs;
  }

  // -- grocery list ------------------------------------------------------------------------

  Stream<List<GroceryItem>> watchGrocery() =>
      select(groceryItems).watch().map((rows) => [for (final r in rows) _item(r)]..sort(compareItems));

  GroceryItem _item(GroceryRow r) => GroceryItem(
    id: r.id,
    key: r.key,
    name: r.name,
    aisle: Aisle.parse(r.aisle),
    amount: r.amount,
    checked: r.checked,
    manual: r.manual,
    sources: [for (final j in jsonDecode(r.sources) as List) GrocerySource.fromJson(j as Map<String, dynamic>)],
    position: r.position,
  );

  GroceryItemsCompanion _row(GroceryItem i) => GroceryItemsCompanion.insert(
    id: i.id.isEmpty ? _uuid.v4() : i.id,
    name: i.name,
    key: i.key,
    aisle: i.aisle.name,
    amount: Value(i.amount),
    checked: Value(i.checked),
    manual: Value(i.manual),
    sources: Value(jsonEncode([for (final s in i.sources) s.toJson()])),
    position: i.position,
    createdAt: DateTime.now().toUtc(),
  );

  Future<Map<String, Aisle>> aisleOverrideMap() async => {
    for (final o in await select(aisleOverrides).get()) o.key: Aisle.parse(o.aisle),
  };

  /// Replaces the generated items with [fresh]. Manual items stay; items still on the list
  /// (same name and aisle) keep their tick.
  Future<void> replaceGenerated(List<GroceryItem> fresh) => transaction(() async {
    final old = [for (final r in await select(groceryItems).get()) _item(r)];
    final kept = carryTicks(fresh, old);
    await (delete(groceryItems)..where((g) => g.manual.equals(false))).go();
    await batch((b) => b.insertAll(groceryItems, [for (final i in kept) _row(i)]));
  });

  Future<void> addManualGroceryItem(String name, {String? amount}) async {
    final overrides = await aisleOverrideMap();
    final trimmed = name.trim();
    await into(groceryItems).insert(
      _row(
        GroceryItem(
          id: '',
          key: normalizeName(trimmed),
          name: trimmed,
          aisle: aisleFor(trimmed, overrides: overrides),
          amount: (amount == null || amount.trim().isEmpty) ? null : amount.trim(),
          manual: true,
          position: 1 << 20,
        ),
      ),
    );
  }

  /// "Add missing to grocery list": manual items for [names] not on the list yet (same
  /// normalized name). Returns how many were added.
  Future<int> addMissingGroceryItems(Iterable<String> names) async {
    final onList = {for (final g in await select(groceryItems).get()) g.key};
    var added = 0;
    for (final n in names) {
      if (n.trim().isEmpty || !onList.add(normalizeName(n))) continue;
      await addManualGroceryItem(n);
      added++;
    }
    return added;
  }

  Future<void> setGroceryChecked(String id, bool checked) =>
      (update(groceryItems)..where((g) => g.id.equals(id))).write(GroceryItemsCompanion(checked: Value(checked)));

  Future<void> deleteGroceryItem(String id) => (delete(groceryItems)..where((g) => g.id.equals(id))).go();

  Future<int> clearCheckedGrocery() => (delete(groceryItems)..where((g) => g.checked.equals(true))).go();

  Future<int> clearGrocery() => delete(groceryItems).go();

  /// Moves an item to [aisle] and remembers the choice for every later list.
  Future<void> moveGroceryItem(GroceryItem item, Aisle aisle) => transaction(() async {
    await (update(
      groceryItems,
    )..where((g) => g.key.equals(item.key))).write(GroceryItemsCompanion(aisle: Value(aisle.name)));
    await into(aisleOverrides).insertOnConflictUpdate(AisleOverridesCompanion.insert(key: item.key, aisle: aisle.name));
  });
}
