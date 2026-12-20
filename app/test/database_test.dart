import 'package:drift/drift.dart' show Variable, driftRuntimeOptions;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/data/db/database.dart';
import 'package:sousbro/data/image_store.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/ui/format.dart';

Recipe _paneerTikka({String title = 'Paneer tikka', List<IngredientGroup>? groups}) => Recipe(
  id: '0b6a6a9e-2f4e-4a51-9b8f-6d3f1a2c7e10',
  title: title,
  servings: 4,
  prepMin: 20,
  cookMin: 15,
  ingredientGroups:
      groups ??
      const [
        IngredientGroup(
          name: 'Marinade',
          items: [
            Ingredient(raw: '1 cup hung curd', quantity: 1, unit: 'cup', item: 'hung curd'),
            Ingredient(
              raw: '2-3 cloves garlic, minced',
              quantity: 2,
              quantityMax: 3,
              unit: 'clove',
              item: 'garlic',
              note: 'minced',
            ),
          ],
        ),
        IngredientGroup(
          name: null,
          items: [
            Ingredient(raw: '200g paneer, cubed', quantity: 200, unit: 'g', item: 'paneer', note: 'cubed'),
            Ingredient(raw: 'Salt to taste', item: 'Salt to taste'),
          ],
        ),
      ],
  steps: const [
    RecipeStep(text: 'Mix the marinade.'),
    RecipeStep(text: 'Grill for 15 minutes.', timerSec: 900),
  ],
  tags: const ['starter', 'grill'],
  diet: const ['vegetarian'],
  nutrition: const Nutrition(kcal: 320),
  imageUrl: 'https://example.com/tikka.jpg',
  sourceUrl: 'https://www.youtube.com/watch?v=abc',
  sourceAuthor: '@tandoorbro',
  sourcePlatform: 'youtube',
  extractionMethod: 'video',
  createdAt: DateTime.utc(2026, 12, 20, 10, 30, 15, 123),
  updatedAt: DateTime.utc(2026, 12, 20, 10, 30, 15, 123),
);

void main() {
  late AppDatabase db;

  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('saves and reads back a recipe with groups, ranges and attribution', () async {
    await db.saveRecipe(_paneerTikka());

    final r = (await db.getRecipe('0b6a6a9e-2f4e-4a51-9b8f-6d3f1a2c7e10'))!;

    expect(r.title, 'Paneer tikka');
    expect(r.servings, 4);
    expect(r.ingredientGroups.map((g) => g.name), ['Marinade', null]);
    final garlic = r.ingredientGroups[0].items[1];
    expect(garlic.raw, '2-3 cloves garlic, minced');
    expect(
      (garlic.quantity, garlic.quantityMax, garlic.unit, garlic.item, garlic.note),
      (2.0, 3.0, 'clove', 'garlic', 'minced'),
    );
    expect(r.ingredientGroups[1].items.map((i) => i.item), ['paneer', 'Salt to taste']);
    expect(r.steps.map((s) => s.timerSec), [null, 900]);
    expect(r.tags, ['starter', 'grill']);
    expect(r.diet, ['vegetarian']);
    expect(r.nutrition?.kcal, 320);
    expect(r.nutrition?.proteinG, isNull);
    expect(
      (r.sourceUrl, r.sourceAuthor, r.sourcePlatform),
      ('https://www.youtube.com/watch?v=abc', '@tandoorbro', 'youtube'),
    );
    expect(r.extractionMethod, 'video');
    expect(r.createdAt, DateTime.utc(2026, 12, 20, 10, 30, 15, 123)); // ms precision survives
    expect(await db.getRecipe('missing'), isNull);
  });

  test('saving again replaces children instead of duplicating them', () async {
    await db.saveRecipe(_paneerTikka());
    await db.saveRecipe(
      _paneerTikka(
        title: 'Paneer tikka v2',
        groups: const [
          IngredientGroup(
            items: [Ingredient(raw: '1 tbsp oil', quantity: 1, unit: 'tbsp', item: 'oil')],
          ),
        ],
      ),
    );

    final r = (await db.getRecipe('0b6a6a9e-2f4e-4a51-9b8f-6d3f1a2c7e10'))!;
    expect(r.title, 'Paneer tikka v2');
    expect(r.ingredientGroups.single.items.single.item, 'oil');
    expect(await db.select(db.ingredients).get(), hasLength(1));
    expect(await db.watchRecipes(query: 'paneer').first, hasLength(1));
  });

  test('full-text search matches title and ingredient prefixes', () async {
    await db.saveRecipe(_paneerTikka());

    Future<List<String>> search(String q) async => [for (final r in await db.watchRecipes(query: q).first) r.title];

    expect(await search(''), ['Paneer tikka']);
    expect(await search('tikk'), ['Paneer tikka']);
    expect(await search('garl'), ['Paneer tikka']);
    expect(await search('HUNG curd'), ['Paneer tikka']);
    expect(await search('chocolate'), isEmpty);
    expect(await search('"pan* OR (x'), isEmpty); // FTS syntax in input is neutralised, not an error
    expect(await search('"pane'), ['Paneer tikka']);
  });

  test('ingredient text shows quantity, unit and item, falling back to raw', () {
    expect(
      ingredientText(
        const Ingredient(raw: '2-3 cloves garlic', quantity: 2, quantityMax: 3, unit: 'clove', item: 'garlic'),
      ),
      '2–3 clove garlic',
    );
    expect(
      ingredientText(const Ingredient(raw: '1½ tsp salt', quantity: 1.5, unit: 'tsp', item: 'salt')),
      '1½ tsp salt',
    );
    expect(ingredientText(const Ingredient(raw: 'Salt to taste', item: 'Salt to taste')), 'Salt to taste');
    expect(formatQuantity(0.999), '1');
    expect(formatQuantity(1.2), '1.2');
  });

  test('soft delete hides a recipe from the list and search; undo brings it back', () async {
    await db.saveRecipe(_paneerTikka());
    const id = '0b6a6a9e-2f4e-4a51-9b8f-6d3f1a2c7e10';
    await db.setDeleted(id, DateTime.utc(2026, 12, 20));
    expect(await db.watchRecipes().first, isEmpty);
    expect(await db.watchRecipes(query: 'paneer').first, isEmpty);
    expect((await db.getRecipe(id))!.deletedAt, DateTime.utc(2026, 12, 20));

    await db.setDeleted(id, null);
    expect((await db.watchRecipes().first).single.id, id);
    expect((await db.watchRecipes(query: 'paneer').first).single.id, id);
  });

  test('edited_at and image_path round-trip', () async {
    final r = _paneerTikka().copyWith(editedAt: DateTime.utc(2026, 12, 21), imagePath: 'a.jpg');
    await db.saveRecipe(r);
    final back = (await db.getRecipe(r.id))!;
    expect(back.editedAt, DateTime.utc(2026, 12, 21));
    expect(back.imagePath, 'a.jpg');
    expect(back.needsCheck, isFalse, reason: 'a reviewed video import no longer asks for a check');
    expect((await db.watchRecipes().first).single.imagePath, 'a.jpg');
  });

  test('purge removes tombstones older than 30 days with their photos, keeps the rest', () async {
    final tmp = await Directory.systemTemp.createTemp('sousbro_img');
    addTearDown(() => tmp.delete(recursive: true));
    final images = ImageStore(tmp);
    final src = File('${tmp.path}/src.jpg')..writeAsBytesSync([1, 2, 3]);
    final oldPhoto = await images.add(src.path);
    final keptPhoto = await images.add(src.path);
    final now = DateTime.utc(2026, 12, 20);

    await db.saveRecipe(
      _paneerTikka().copyWith(id: 'old', imagePath: oldPhoto, deletedAt: now.subtract(const Duration(days: 31))),
    );
    await db.saveRecipe(
      _paneerTikka().copyWith(id: 'recent', imagePath: keptPhoto, deletedAt: now.subtract(const Duration(days: 29))),
    );
    await db.saveRecipe(_paneerTikka().copyWith(id: 'live'));

    expect(await purgeTombstones(db, images, now: now), 1);
    expect(await db.getRecipe('old'), isNull);
    expect(images.file(oldPhoto).existsSync(), isFalse);
    expect(await db.getRecipe('recent'), isNotNull);
    expect(images.file(keptPhoto).existsSync(), isTrue);
    expect(await db.getRecipe('live'), isNotNull);
    final orphans = await db
        .customSelect(
          'SELECT COUNT(*) AS c FROM ingredient_groups WHERE recipe_id = ?',
          variables: [Variable.withString('old')],
        )
        .getSingle();
    expect(orphans.read<int>('c'), 0);
  });
}
