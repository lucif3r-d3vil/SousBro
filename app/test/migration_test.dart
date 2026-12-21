import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/data/db/database.dart';
import 'package:sousbro/data/db/plan_queries.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/grocery/aisles.dart';
import 'package:sousbro/plan/meal_plan.dart';

import 'generated_migrations/schema.dart';
import 'generated_migrations/schema_v1.dart' as v1;
import 'generated_migrations/schema_v2.dart' as v2;
import 'generated_migrations/schema_v3.dart' as v3;
import 'generated_migrations/schema_v4.dart' as v4;
import 'generated_migrations/schema_v5.dart' as v5;
import 'generated_migrations/schema_v6.dart' as v6;

void main() {
  late SchemaVerifier verifier;

  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    verifier = SchemaVerifier(GeneratedHelper());
  });

  test('v1 -> v2 keeps existing recipes, groups, ingredients and steps', () async {
    final schema = await verifier.schemaAt(1);
    final old = v1.DatabaseAtV1(schema.newConnection());
    await old.customStatement(
      "INSERT INTO recipes (id, title, tags, diet, image_url, source_url, extraction_method, created_at, updated_at) "
      "VALUES ('r1', 'Old dal', '[\"lentils\"]', '[]', 'https://site.example/dal.jpg', 'https://site.example/dal', "
      "'llm', '2026-01-02T03:04:05.000Z', '2026-01-02T03:04:05.000Z')",
    );
    await old.customStatement(
      "INSERT INTO ingredient_groups (id, recipe_id, position, name) VALUES (1, 'r1', 0, NULL)",
    );
    await old.customStatement(
      "INSERT INTO ingredients (group_id, position, raw, quantity, unit, item) "
      "VALUES (1, 0, '1 cup toor dal', 1.0, 'cup', 'toor dal')",
    );
    await old.customStatement("INSERT INTO steps (recipe_id, position, text) VALUES ('r1', 0, 'Boil the dal.')");
    await old.close();

    final db = AppDatabase(schema.newConnection());
    final r = (await db.getRecipe('r1'))!;
    expect(r.title, 'Old dal');
    expect(r.tags, ['lentils']);
    expect(r.sourceUrl, 'https://site.example/dal');
    expect(r.ingredientGroups.single.items.single.raw, '1 cup toor dal');
    expect(r.ingredientGroups.single.items.single.unit, 'cup');
    expect(r.steps.single.text, 'Boil the dal.');
    expect(r.editedAt, isNull);
    expect(r.imagePath, isNull);
    expect(r.needsCheck, isTrue, reason: 'an unreviewed llm import still asks for a check');
    await db.close();
  });

  test('v2 -> v3 keeps existing recipes and their search; translations start empty', () async {
    final schema = await verifier.schemaAt(2);
    final old = v2.DatabaseAtV2(schema.newConnection());
    await old.customStatement(
      "INSERT INTO recipes (id, title, tags, diet, source_url, extraction_method, created_at, updated_at, "
      "edited_at, image_path) VALUES ('r2', 'Poha', '[]', '[]', 'https://site.example/poha', 'schema', "
      "'2026-06-01T00:00:00.000Z', '2026-06-01T00:00:00.000Z', '2026-06-02T00:00:00.000Z', 'poha.jpg')",
    );
    await old.customStatement(
      "INSERT INTO ingredient_groups (id, recipe_id, position, name) VALUES (1, 'r2', 0, NULL)",
    );
    await old.customStatement(
      "INSERT INTO ingredients (group_id, position, raw, quantity, unit, item) "
      "VALUES (1, 0, '2 cups thick poha', 2.0, 'cup', 'thick poha')",
    );
    await old.customStatement("INSERT INTO steps (recipe_id, position, text) VALUES ('r2', 0, 'Rinse the poha.')");
    // recipe_search is created by a raw statement in onCreate, so the generated schema lacks it.
    await old.customStatement(
      "CREATE VIRTUAL TABLE recipe_search USING fts5("
      "recipe_id UNINDEXED, title, ingredients, tokenize = 'unicode61 remove_diacritics 2')",
    );
    await old.customStatement(
      "INSERT INTO recipe_search (recipe_id, title, ingredients) VALUES ('r2', 'Poha', 'thick poha')",
    );
    await old.close();

    final db = AppDatabase(schema.newConnection());
    final r = (await db.getRecipe('r2'))!;
    expect(r.title, 'Poha');
    expect(r.imagePath, 'poha.jpg');
    expect(r.editedAt, isNotNull);
    expect(r.ingredientGroups.single.items.single.quantity, 2);
    expect(r.steps.single.text, 'Rinse the poha.');
    expect(await db.getTranslations('r2'), isEmpty);
    expect((await db.watchRecipes(query: 'poha').first).single.id, 'r2');
    await db.close();
  });

  test('v1 -> v4 keeps a v1 recipe', () async {
    final schema = await verifier.schemaAt(1);
    final old = v1.DatabaseAtV1(schema.newConnection());
    await old.customStatement(
      "INSERT INTO recipes (id, title, tags, diet, created_at, updated_at) "
      "VALUES ('r1', 'Old dal', '[]', '[]', '2026-01-02T03:04:05.000Z', '2026-01-02T03:04:05.000Z')",
    );
    await old.close();
    final db = AppDatabase(schema.newConnection());
    expect((await db.getRecipe('r1'))!.title, 'Old dal');
    expect(await db.watchPlan('2026-01-01', '2026-12-31').first, isEmpty);
    await db.close();
  });

  test('v3 -> v4 keeps recipes, translations and search; plan and list start empty and work', () async {
    final schema = await verifier.schemaAt(3);
    final old = v3.DatabaseAtV3(schema.newConnection());
    await old.customStatement(
      "INSERT INTO recipes (id, title, servings, tags, diet, source_url, extraction_method, created_at, updated_at) "
      "VALUES ('r3', 'Misal', 4, '[]', '[]', 'https://site.example/misal', 'schema', "
      "'2026-06-01T00:00:00.000Z', '2026-06-01T00:00:00.000Z')",
    );
    await old.customStatement(
      "INSERT INTO ingredient_groups (id, recipe_id, position, name) VALUES (1, 'r3', 0, NULL)",
    );
    await old.customStatement(
      "INSERT INTO ingredients (group_id, position, raw, quantity, unit, item) "
      "VALUES (1, 0, '2 cups matki sprouts', 2.0, 'cup', 'matki sprouts')",
    );
    await old.customStatement(
      "INSERT INTO recipe_translations (recipe_id, lang, payload, search_title, search_ingredients, prompt_version, "
      "created_at) VALUES ('r3', 'mr', '{\"lang\":\"mr\",\"title\":\"मिसळ\",\"groups\":[],\"ingredients\":[],"
      "\"steps\":[],\"source_hash\":\"h\",\"prompt_version\":\"t1\",\"created_at\":\"2026-06-02T00:00:00.000Z\"}', "
      "'मिसळ', '', 't1', "
      "'2026-06-02T00:00:00.000Z')",
    );
    await old.customStatement(
      "CREATE VIRTUAL TABLE recipe_search USING fts5("
      "recipe_id UNINDEXED, title, ingredients, tokenize = 'unicode61 remove_diacritics 2')",
    );
    await old.customStatement(
      "INSERT INTO recipe_search (recipe_id, title, ingredients) VALUES ('r3', 'Misal', 'matki')",
    );
    await old.close();

    final db = AppDatabase(schema.newConnection());
    final r = (await db.getRecipe('r3'))!;
    expect(r.title, 'Misal');
    expect(r.servings, 4);
    expect(r.ingredientGroups.single.items.single.raw, '2 cups matki sprouts');
    expect((await db.getTranslations('r3')).single.lang, 'mr');
    expect((await db.watchRecipes(query: 'misal').first).single.id, 'r3');
    expect(await db.watchGrocery().first, isEmpty);
    expect(await db.aisleOverrideMap(), isEmpty);

    await db.addPlanEntry(day: '2026-12-21', slot: MealSlot.dinner, recipeId: 'r3', servings: 8);
    final entry = (await db.watchPlan('2026-12-21', '2026-12-27').first).single;
    expect((entry.recipeTitle, entry.factor), ('Misal', 2.0));
    await db.addManualGroceryItem('Matki');
    await db.moveGroceryItem((await db.watchGrocery().first).single, Aisle.grainsDals);
    expect(await db.aisleOverrideMap(), {'matki': Aisle.grainsDals});
    await db.close();
  });

  test('every older schema (v1..v6) migrates to the current v7 schema', () async {
    for (final from in [1, 2, 3, 4, 5, 6]) {
      final db = AppDatabase(await verifier.startAt(from));
      await verifier.migrateAndValidate(db, 7);
      await db.close();
    }
  });

  test('v4 -> v5 keeps recipes, plan and aisle choices; new fields start empty and work', () async {
    final schema = await verifier.schemaAt(4);
    final old = v4.DatabaseAtV4(schema.newConnection());
    await old.customStatement(
      "INSERT INTO recipes (id, title, tags, diet, source_url, created_at, updated_at, edited_at) "
      "VALUES ('r1', 'Chicken curry', '[]', '[]', 'https://site.example/curry', "
      "'2026-01-02T03:04:05.000Z', '2026-01-02T03:04:05.000Z', '2026-01-03T00:00:00.000Z')",
    );
    await old.customStatement("INSERT INTO ingredient_groups (id, recipe_id, position) VALUES (1, 'r1', 0)");
    await old.customStatement(
      "INSERT INTO ingredients (group_id, position, raw, item) VALUES (1, 0, '500 g chicken', 'chicken')",
    );
    await old.customStatement(
      "INSERT INTO meal_plan_entries (id, day, slot, position, recipe_id, created_at) "
      "VALUES ('p1', '2026-01-05', 'dinner', 0, 'r1', '2026-01-02T03:04:05.000Z')",
    );
    await old.customStatement("INSERT INTO aisle_overrides (key, aisle) VALUES ('matki', 'grainsDals')");
    await old.close();

    final db = AppDatabase(schema.newConnection());
    final r = (await db.getRecipe('r1'))!;
    expect(r.title, 'Chicken curry');
    expect(r.sourceUrl, 'https://site.example/curry');
    expect(r.ingredientGroups.single.items.single.item, 'chicken');
    expect(r.dietMark, isNull);
    expect(r.intro, isNull);
    expect(await db.aisleOverrideMap(), {'matki': Aisle.grainsDals});
    expect(await db.select(db.mealPlanEntries).get(), hasLength(1));
    expect(await db.watchEmojiOverrides().first, isEmpty);

    await db.setDietMark('r1', 'veg');
    await db.setIntro(
      'r1',
      RecipeIntro(
        text: 'A cosy curry.',
        tips: const ['Brown the onions well.'],
        promptVersion: 'intro-v1',
        createdAt: DateTime.utc(2026, 2, 1),
      ),
    );
    await db.setEmojiOverride('chicken', '🐔');
    final after = (await db.getRecipe('r1'))!;
    expect(after.dietMark, 'veg');
    expect(after.intro!.tips, ['Brown the onions well.']);
    expect(await db.watchEmojiOverrides().first, {'chicken': '🐔'});
    final summary = (await db.watchRecipes().first).single;
    expect(summary.ingredientNames, ['chicken']);
    expect(summary.dietMark, 'veg');
    await db.close();
  });

  test('v5 -> v6 keeps recipes, emoji choices and intros; nutrition matches start empty and work', () async {
    final schema = await verifier.schemaAt(5);
    final old = v5.DatabaseAtV5(schema.newConnection());
    await old.customStatement(
      "INSERT INTO recipes (id, title, tags, diet, created_at, updated_at, diet_mark) "
      "VALUES ('r1', 'Paneer bhurji', '[]', '[]', '2026-03-02T03:04:05.000Z', '2026-03-02T03:04:05.000Z', 'veg')",
    );
    await old.customStatement("INSERT INTO ingredient_groups (id, recipe_id, position) VALUES (1, 'r1', 0)");
    await old.customStatement(
      "INSERT INTO ingredients (group_id, position, raw, quantity, unit, item) "
      "VALUES (1, 0, '200 g paneer', 200.0, 'g', 'paneer')",
    );
    await old.customStatement("INSERT INTO emoji_overrides (key, emoji) VALUES ('paneer', '🧀')");
    await old.close();

    final db = AppDatabase(schema.newConnection());
    final r = (await db.getRecipe('r1'))!;
    expect(r.dietMark, 'veg');
    expect(r.ingredientGroups.single.items.single.quantity, 200);
    expect(await db.watchEmojiOverrides().first, {'paneer': '🧀'});
    expect(await db.watchNutritionMatches().first, isEmpty);

    await db.setNutritionMatch('paneer', 'paneer', source: 'user', now: DateTime.utc(2026, 4, 1));
    await db.setNutritionMatch('paneer', 'ricotta', source: 'ai');
    final m = (await db.watchNutritionMatches().first)['paneer']!;
    expect((m.foodId, m.source), ('paneer', 'user'), reason: 'an AI pick never replaces the user choice');
    await db.close();
  });

  test('v6 -> v7 keeps recipes and plan; favourites and cookbooks start empty and work', () async {
    final schema = await verifier.schemaAt(6);
    final old = v6.DatabaseAtV6(schema.newConnection());
    await old.customStatement(
      "INSERT INTO recipes (id, title, tags, diet, source_url, created_at, updated_at, diet_mark) "
      "VALUES ('r1', 'Dal tadka', '[]', '[]', 'https://site.example/dal', "
      "'2026-05-02T03:04:05.000Z', '2026-05-02T03:04:05.000Z', 'veg')",
    );
    await old.customStatement(
      "INSERT INTO meal_plan_entries (id, day, slot, position, recipe_id, created_at) "
      "VALUES ('p1', '2026-05-05', 'dinner', 0, 'r1', '2026-05-02T03:04:05.000Z')",
    );
    await old.customStatement(
      "INSERT INTO nutrition_matches (key, food_id, source, updated_at) "
      "VALUES ('toor dal', 'pigeon_peas', 'user', '2026-05-02T03:04:05.000Z')",
    );
    await old.close();

    final db = AppDatabase(schema.newConnection());
    final r = (await db.getRecipe('r1'))!;
    expect((r.title, r.dietMark, r.favourite), ('Dal tadka', 'veg', false));
    expect(await db.select(db.mealPlanEntries).get(), hasLength(1));
    expect((await db.watchNutritionMatches().first).keys, ['toor dal']);
    expect(await db.watchCookbooks().first, isEmpty);

    await db.setFavourite('r1', true);
    await db.createCookbook(id: 'c1', name: 'Weeknights', emoji: '🍲');
    await db.setRecipeCookbooks('r1', {'c1'});
    final summary = (await db.watchRecipes().first).single;
    expect(summary.favourite, isTrue);
    expect(summary.createdAt, DateTime.utc(2026, 5, 2, 3, 4, 5));
    final book = (await db.watchCookbooks().first).single;
    expect((book.name, book.emoji, book.count), ('Weeknights', '🍲', 1));
    await db.close();
  });
}
