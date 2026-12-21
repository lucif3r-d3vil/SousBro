import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import '../recipe.dart';
import '../translation.dart';

part 'database.g.dart';

// Tables mirror the Recipe JSON contract (CLAUDE.md "Core data model"). The device DB is the source of truth.

@DataClassName('RecipeRow')
class Recipes extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get description => text().nullable()();
  RealColumn get servings => real().nullable()();
  IntColumn get prepMin => integer().nullable()();
  IntColumn get cookMin => integer().nullable()();
  IntColumn get totalMin => integer().nullable()();
  TextColumn get tags => text().withDefault(const Constant('[]'))(); // JSON list
  TextColumn get cuisine => text().nullable()();
  TextColumn get mealType => text().nullable()();
  TextColumn get diet => text().withDefault(const Constant('[]'))(); // JSON list
  RealColumn get kcal => real().nullable()();
  RealColumn get proteinG => real().nullable()();
  RealColumn get carbsG => real().nullable()();
  RealColumn get fatG => real().nullable()();
  TextColumn get imageUrl => text().nullable()();
  TextColumn get sourceUrl => text().nullable()();
  TextColumn get sourceAuthor => text().nullable()();
  TextColumn get sourcePlatform => text().nullable()();
  TextColumn get language => text().nullable()();
  TextColumn get notes => text().nullable()();
  TextColumn get extractionMethod => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  // v2: app-only, not in the Recipe JSON.
  DateTimeColumn get editedAt => dateTime().nullable()();
  TextColumn get imagePath => text().nullable()();
  // v5: app-only. The user's veg/non-veg choice (null: inferred) and "About this dish" (JSON).
  TextColumn get dietMark => text().nullable()();
  TextColumn get intro => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('IngredientGroupRow')
class IngredientGroups extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get recipeId => text().references(Recipes, #id, onDelete: KeyAction.cascade)();
  IntColumn get position => integer()();
  TextColumn get name => text().nullable()();
}

@DataClassName('IngredientRow')
class Ingredients extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get groupId => integer().references(IngredientGroups, #id, onDelete: KeyAction.cascade)();
  IntColumn get position => integer()();
  TextColumn get raw => text()();
  RealColumn get quantity => real().nullable()();
  RealColumn get quantityMax => real().nullable()();
  TextColumn get unit => text().nullable()();
  TextColumn get item => text()();
  TextColumn get note => text().nullable()();
}

@DataClassName('StepRow')
class Steps extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get recipeId => text().references(Recipes, #id, onDelete: KeyAction.cascade)();
  IntColumn get position => integer()();
  TextColumn get body => text().named('text')();
  IntColumn get timerSec => integer().nullable()();
}

/// v3: a recipe's text in another language. The original recipe is never changed. Search
/// covers both ([searchTitle], [searchIngredients] go into recipe_search).
@DataClassName('TranslationRow')
class RecipeTranslations extends Table {
  TextColumn get recipeId => text().references(Recipes, #id, onDelete: KeyAction.cascade)();
  TextColumn get lang => text()();
  TextColumn get payload => text()(); // RecipeTranslation JSON
  TextColumn get searchTitle => text()();
  TextColumn get searchIngredients => text()();
  TextColumn get promptVersion => text()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {recipeId, lang};
}

/// v4: a planned meal on a day (local-only). Either a recipe or free text ([note]). Entries of
/// a soft-deleted recipe are hidden (Undo brings them back) and go with it when it's purged.
@DataClassName('PlanEntryRow')
@TableIndex(name: 'meal_plan_entries_day', columns: {#day})
class MealPlanEntries extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()(); // yyyy-MM-dd, the local date
  TextColumn get slot => text()(); // MealSlot.name
  IntColumn get position => integer()();
  TextColumn get recipeId => text().nullable().references(Recipes, #id, onDelete: KeyAction.cascade)();
  TextColumn get note => text().nullable()();
  RealColumn get servings => real().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// v4: the grocery list (one list, local-only). Generated items are replaced on regenerate;
/// manual ones stay.
@DataClassName('GroceryRow')
class GroceryItems extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get key => text()(); // normalizeName(name)
  TextColumn get aisle => text()(); // Aisle.name
  TextColumn get amount => text().nullable()();
  BoolColumn get checked => boolean().withDefault(const Constant(false))();
  BoolColumn get manual => boolean().withDefault(const Constant(false))();
  TextColumn get sources => text().withDefault(const Constant('[]'))(); // JSON [{id, title}]
  IntColumn get position => integer()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// v4: aisles the user picked for items, by normalized name. Used for every later list.
@DataClassName('AisleOverrideRow')
class AisleOverrides extends Table {
  TextColumn get key => text()();
  TextColumn get aisle => text()();

  @override
  Set<Column> get primaryKey => {key};
}

/// v5: emojis the user picked for ingredients (long-press), by normalized name. Used everywhere.
@DataClassName('EmojiOverrideRow')
class EmojiOverrides extends Table {
  TextColumn get key => text()();
  TextColumn get emoji => text()();

  @override
  Set<Column> get primaryKey => {key};
}

/// v6: which food of the nutrition table an ingredient name means, by nutrition key
/// (normalized name, "cooked " in front for cooked lines). [foodId] null = the AI found none.
/// source: user (the "Nutrition match" sheet, wins everywhere) or ai (cached pick).
@DataClassName('NutritionMatchRow')
class NutritionMatches extends Table {
  TextColumn get key => text()();
  TextColumn get foodId => text().nullable()();
  TextColumn get source => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {key};
}

@DriftDatabase(
  tables: [
    Recipes,
    IngredientGroups,
    Ingredients,
    Steps,
    RecipeTranslations,
    MealPlanEntries,
    GroceryItems,
    AisleOverrides,
    EmojiOverrides,
    NutritionMatches,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _open());

  /// The share-sheet engine and the main engine run in the same process: sharing one drift
  /// isolate keeps both UIs' streams in sync. WAL + busy_timeout (set in beforeOpen) cover the
  /// case where they end up as separate connections.
  static QueryExecutor _open() =>
      driftDatabase(name: 'sousbro', native: const DriftNativeOptions(shareAcrossIsolates: true));

  @override
  int get schemaVersion => 6;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await customStatement(
        "CREATE VIRTUAL TABLE recipe_search USING fts5("
        "recipe_id UNINDEXED, title, ingredients, tokenize = 'unicode61 remove_diacritics 2')",
      );
    },
    // Additive only: never drop or rewrite existing recipes.
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.addColumn(recipes, recipes.editedAt);
        await m.addColumn(recipes, recipes.imagePath);
      }
      if (from < 3) await m.createTable(recipeTranslations);
      if (from < 4) {
        await m.createTable(mealPlanEntries);
        await m.createIndex(mealPlanEntriesDay);
        await m.createTable(groceryItems);
        await m.createTable(aisleOverrides);
      }
      if (from < 5) {
        await m.addColumn(recipes, recipes.dietMark);
        await m.addColumn(recipes, recipes.intro);
        await m.createTable(emojiOverrides);
      }
      if (from < 6) await m.createTable(nutritionMatches);
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA busy_timeout = 5000');
      await customStatement('PRAGMA journal_mode = WAL');
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  /// Insert or replace a recipe with its groups, ingredients and steps, and refresh its search
  /// row, in one short transaction.
  Future<void> saveRecipe(Recipe r) => transaction(() async {
    await into(recipes).insertOnConflictUpdate(
      RecipesCompanion.insert(
        id: r.id,
        title: r.title,
        description: Value(r.description),
        servings: Value(r.servings),
        prepMin: Value(r.prepMin),
        cookMin: Value(r.cookMin),
        totalMin: Value(r.totalMin),
        tags: Value(jsonEncode(r.tags)),
        cuisine: Value(r.cuisine),
        mealType: Value(r.mealType),
        diet: Value(jsonEncode(r.diet)),
        kcal: Value(r.nutrition?.kcal),
        proteinG: Value(r.nutrition?.proteinG),
        carbsG: Value(r.nutrition?.carbsG),
        fatG: Value(r.nutrition?.fatG),
        imageUrl: Value(r.imageUrl),
        sourceUrl: Value(r.sourceUrl),
        sourceAuthor: Value(r.sourceAuthor),
        sourcePlatform: Value(r.sourcePlatform),
        language: Value(r.language),
        notes: Value(r.notes),
        extractionMethod: Value(r.extractionMethod),
        createdAt: r.createdAt,
        updatedAt: r.updatedAt,
        deletedAt: Value(r.deletedAt),
        editedAt: Value(r.editedAt),
        imagePath: Value(r.imagePath),
        dietMark: Value(r.dietMark),
        intro: Value(r.intro == null ? null : jsonEncode(r.intro!.toJson())),
      ),
    );
    // Children are replaced wholesale (ingredients go with their groups via cascade).
    await (delete(ingredientGroups)..where((g) => g.recipeId.equals(r.id))).go();
    await (delete(steps)..where((s) => s.recipeId.equals(r.id))).go();
    for (final (gi, g) in r.ingredientGroups.indexed) {
      final groupId = await into(ingredientGroups)
          .insert(IngredientGroupsCompanion.insert(recipeId: r.id, position: gi, name: Value(g.name)));
      await batch(
        (b) => b.insertAll(ingredients, [
          for (final (ii, i) in g.items.indexed)
            IngredientsCompanion.insert(
              groupId: groupId,
              position: ii,
              raw: i.raw,
              quantity: Value(i.quantity),
              quantityMax: Value(i.quantityMax),
              unit: Value(i.unit),
              item: i.item,
              note: Value(i.note),
            ),
        ]),
      );
    }
    await batch(
      (b) => b.insertAll(steps, [
        for (final (si, s) in r.steps.indexed)
          StepsCompanion.insert(recipeId: r.id, position: si, body: s.text, timerSec: Value(s.timerSec)),
      ]),
    );
    final ingredientText = [for (final g in r.ingredientGroups) ...g.items.map((i) => i.item)].join('\n');
    await customStatement('DELETE FROM recipe_search WHERE recipe_id = ?', [r.id]);
    await customStatement('INSERT INTO recipe_search (recipe_id, title, ingredients) VALUES (?, ?, ?)', [
      r.id,
      r.title,
      ingredientText,
    ]);
    await _indexTranslations(r.id);
  });

  /// One extra search row per translation, so a search in either language finds the recipe.
  Future<void> _indexTranslations(String recipeId) => customStatement(
    'INSERT INTO recipe_search (recipe_id, title, ingredients) '
    'SELECT recipe_id, search_title, search_ingredients FROM recipe_translations WHERE recipe_id = ?',
    [recipeId],
  );

  /// Stores (or replaces) [t] for [recipeId]. The recipe itself is not touched.
  Future<void> saveTranslation(String recipeId, RecipeTranslation t) => transaction(() async {
    await into(recipeTranslations).insertOnConflictUpdate(
      RecipeTranslationsCompanion.insert(
        recipeId: recipeId,
        lang: t.lang,
        payload: jsonEncode(t.toJson()),
        searchTitle: t.title,
        searchIngredients: t.searchIngredients,
        promptVersion: t.promptVersion,
        createdAt: t.createdAt,
      ),
    );
    await _reindex(recipeId);
  });

  Future<void> deleteTranslation(String recipeId, String lang) => transaction(() async {
    await (delete(recipeTranslations)..where((t) => t.recipeId.equals(recipeId) & t.lang.equals(lang))).go();
    await _reindex(recipeId);
  });

  /// Rebuilds a recipe's search rows (original + translations) without touching the recipe.
  Future<void> _reindex(String recipeId) async {
    final r = await getRecipe(recipeId);
    if (r == null) return;
    await customStatement('DELETE FROM recipe_search WHERE recipe_id = ?', [recipeId]);
    await customStatement('INSERT INTO recipe_search (recipe_id, title, ingredients) VALUES (?, ?, ?)', [
      r.id,
      r.title,
      [for (final g in r.ingredientGroups) ...g.items.map((i) => i.item)].join('\n'),
    ]);
    await _indexTranslations(recipeId);
  }

  /// A recipe's translations, by language code.
  Future<List<RecipeTranslation>> getTranslations(String recipeId) async {
    final rows =
        await (select(recipeTranslations)
              ..where((t) => t.recipeId.equals(recipeId))
              ..orderBy([(t) => OrderingTerm(expression: t.lang)]))
            .get();
    return [for (final row in rows) RecipeTranslation.fromJson(jsonDecode(row.payload) as Map<String, dynamic>)];
  }

  Stream<List<RecipeTranslation>> watchTranslations(String recipeId) =>
      (select(recipeTranslations)..where((t) => t.recipeId.equals(recipeId))).watch().map(
        (rows) =>
            [for (final row in rows) RecipeTranslation.fromJson(jsonDecode(row.payload) as Map<String, dynamic>)]
              ..sort((a, b) => a.lang.compareTo(b.lang)),
      );

  /// Live list of recipes, newest first. A non-empty [query] searches titles and ingredients.
  Stream<List<RecipeSummary>> watchRecipes({String query = ''}) {
    final match = ftsQuery(query);
    const cols =
        'r.id, r.title, r.image_url, r.image_path, r.source_author, r.source_platform, r.source_url, '
        'r.servings, COALESCE(r.total_min, CASE WHEN r.prep_min IS NULL AND r.cook_min IS NULL THEN NULL '
        'ELSE IFNULL(r.prep_min, 0) + IFNULL(r.cook_min, 0) END) AS time_min, r.cuisine, r.diet_mark, '
        '(SELECT group_concat(item, char(10)) FROM (SELECT i.item FROM ingredients i '
        'JOIN ingredient_groups g ON g.id = i.group_id WHERE g.recipe_id = r.id '
        'ORDER BY g.position, i.position)) AS items';
    final sql = match == null
        ? 'SELECT $cols FROM recipes r WHERE r.deleted_at IS NULL ORDER BY r.created_at DESC'
        // A recipe has one search row per language: keep its best match once.
        : 'SELECT $cols FROM (SELECT recipe_id, MIN(rank) AS best FROM recipe_search '
              'WHERE recipe_search MATCH ? GROUP BY recipe_id) s JOIN recipes r ON r.id = s.recipe_id '
              'WHERE r.deleted_at IS NULL ORDER BY s.best';
    return customSelect(
      sql,
      variables: [if (match != null) Variable.withString(match)],
      readsFrom: {recipes, recipeTranslations, ingredients, ingredientGroups},
    ).watch().map(
      (rows) => [
        for (final row in rows)
          RecipeSummary(
            id: row.read<String>('id'),
            title: row.read<String>('title'),
            imageUrl: row.readNullable<String>('image_url'),
            imagePath: row.readNullable<String>('image_path'),
            sourceAuthor: row.readNullable<String>('source_author'),
            sourcePlatform: row.readNullable<String>('source_platform'),
            sourceUrl: row.readNullable<String>('source_url'),
            servings: row.readNullable<double>('servings'),
            totalMin: row.readNullable<int>('time_min'),
            cuisine: row.readNullable<String>('cuisine'),
            dietMark: row.readNullable<String>('diet_mark'),
            ingredientNames: row.readNullable<String>('items')?.split('\n') ?? const [],
          ),
      ],
    );
  }

  /// Every live recipe's servings and ingredients (for nutrition on cards and in the plan).
  Stream<Map<String, ({double? servings, List<Ingredient> items})>> watchIngredientsByRecipe() => customSelect(
    'SELECT r.id, r.servings, i.raw, i.quantity, i.quantity_max, i.unit, i.item, i.note FROM recipes r '
    'LEFT JOIN ingredient_groups g ON g.recipe_id = r.id LEFT JOIN ingredients i ON i.group_id = g.id '
    'WHERE r.deleted_at IS NULL ORDER BY r.id, g.position, i.position',
    readsFrom: {recipes, ingredients, ingredientGroups},
  ).watch().map((rows) {
    final out = <String, ({double? servings, List<Ingredient> items})>{};
    for (final row in rows) {
      final id = row.read<String>('id');
      final entry = out.putIfAbsent(id, () => (servings: row.readNullable<double>('servings'), items: <Ingredient>[]));
      final raw = row.readNullable<String>('raw');
      if (raw == null) continue;
      entry.items.add(
        Ingredient(
          raw: raw,
          quantity: row.readNullable<double>('quantity'),
          quantityMax: row.readNullable<double>('quantity_max'),
          unit: row.readNullable<String>('unit'),
          item: row.read<String>('item'),
          note: row.readNullable<String>('note'),
        ),
      );
    }
    return out;
  });

  /// Turns user input into a safe FTS5 prefix query: `chick pea` -> `"chick"* "pea"*`.
  static String? ftsQuery(String input) {
    final terms = input
        .split(RegExp(r'\s+'))
        .map((t) => t.replaceAll('"', ''))
        .where((t) => t.isNotEmpty)
        .map((t) => '"$t"*');
    return terms.isEmpty ? null : terms.join(' ');
  }

  /// Every recipe not deleted, whole (Ask Bro scores them offline). Newest first.
  Future<List<Recipe>> activeRecipes() async {
    final ids =
        await (selectOnly(recipes)
              ..addColumns([recipes.id])
              ..where(recipes.deletedAt.isNull())
              ..orderBy([OrderingTerm(expression: recipes.createdAt, mode: OrderingMode.desc)]))
            .map((r) => r.read(recipes.id)!)
            .get();
    return [for (final id in ids) ?(await getRecipe(id))];
  }

  Future<Recipe?> getRecipe(String id) async {
    final row = await (select(recipes)..where((r) => r.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    final groupRows =
        await (select(ingredientGroups)
              ..where((g) => g.recipeId.equals(id))
              ..orderBy([(g) => OrderingTerm(expression: g.position)]))
            .get();
    final itemRows = groupRows.isEmpty
        ? <IngredientRow>[]
        : await (select(ingredients)
                ..where((i) => i.groupId.isIn(groupRows.map((g) => g.id)))
                ..orderBy([(i) => OrderingTerm(expression: i.position)]))
              .get();
    final stepRows =
        await (select(steps)
              ..where((s) => s.recipeId.equals(id))
              ..orderBy([(s) => OrderingTerm(expression: s.position)]))
            .get();

    final hasNutrition = [row.kcal, row.proteinG, row.carbsG, row.fatG].any((v) => v != null);
    return Recipe(
      id: row.id,
      title: row.title,
      description: row.description,
      servings: row.servings,
      prepMin: row.prepMin,
      cookMin: row.cookMin,
      totalMin: row.totalMin,
      ingredientGroups: [
        for (final g in groupRows)
          IngredientGroup(
            name: g.name,
            items: [
              for (final i in itemRows.where((i) => i.groupId == g.id))
                Ingredient(
                  raw: i.raw,
                  quantity: i.quantity,
                  quantityMax: i.quantityMax,
                  unit: i.unit,
                  item: i.item,
                  note: i.note,
                ),
            ],
          ),
      ],
      steps: [for (final s in stepRows) RecipeStep(text: s.body, timerSec: s.timerSec)],
      tags: (jsonDecode(row.tags) as List).cast<String>(),
      cuisine: row.cuisine,
      mealType: row.mealType,
      diet: (jsonDecode(row.diet) as List).cast<String>(),
      nutrition: hasNutrition
          ? Nutrition(kcal: row.kcal, proteinG: row.proteinG, carbsG: row.carbsG, fatG: row.fatG)
          : null,
      imageUrl: row.imageUrl,
      sourceUrl: row.sourceUrl,
      sourceAuthor: row.sourceAuthor,
      sourcePlatform: row.sourcePlatform,
      language: row.language,
      notes: row.notes,
      extractionMethod: row.extractionMethod,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      deletedAt: row.deletedAt,
      editedAt: row.editedAt,
      imagePath: row.imagePath,
      dietMark: row.dietMark,
      intro: row.intro == null ? null : RecipeIntro.tryFromJson(jsonDecode(row.intro!)),
    );
  }

  /// Sets (or, with null, removes) a recipe's intro. Counts as a change (newer `updated_at`).
  Future<void> setIntro(String id, RecipeIntro? intro) => (update(recipes)..where((r) => r.id.equals(id))).write(
    RecipesCompanion(
      intro: Value(intro == null ? null : jsonEncode(intro.toJson())),
      updatedAt: Value(DateTime.now().toUtc()),
    ),
  );

  /// The user's veg/non-veg choice ([DietMark.key]), or null to go back to the guess.
  Future<void> setDietMark(String id, String? mark) => (update(recipes)..where((r) => r.id.equals(id))).write(
    RecipesCompanion(dietMark: Value(mark), updatedAt: Value(DateTime.now().toUtc())),
  );

  /// The user's ingredient emojis, by normalized name.
  Stream<Map<String, String>> watchEmojiOverrides() =>
      select(emojiOverrides).watch().map((rows) => {for (final r in rows) r.key: r.emoji});

  /// Nutrition matches (user choices and cached AI picks), by nutrition key.
  Stream<Map<String, NutritionMatchRow>> watchNutritionMatches() =>
      select(nutritionMatches).watch().map((rows) => {for (final r in rows) r.key: r});

  Future<Map<String, NutritionMatchRow>> nutritionMatchesFor(Iterable<String> keys) async {
    final rows = await (select(nutritionMatches)..where((m) => m.key.isIn(keys.toSet()))).get();
    return {for (final r in rows) r.key: r};
  }

  /// Stores a match. A cached AI pick never replaces the user's own choice.
  Future<void> setNutritionMatch(String key, String? foodId, {required String source, DateTime? now}) =>
      transaction(() async {
        if (source != 'user') {
          final existing = await (select(nutritionMatches)..where((m) => m.key.equals(key))).getSingleOrNull();
          if (existing?.source == 'user') return;
        }
        await into(nutritionMatches).insertOnConflictUpdate(
          NutritionMatchRow(key: key, foodId: foodId, source: source, updatedAt: (now ?? DateTime.now()).toUtc()),
        );
      });

  /// Forgets the match for [key] (back to the offline match).
  Future<void> clearNutritionMatch(String key) => (delete(nutritionMatches)..where((m) => m.key.equals(key))).go();

  /// Remembers [emoji] for every ingredient named [key] (normalized); null forgets it.
  Future<void> setEmojiOverride(String key, String? emoji) => emoji == null
      ? (delete(emojiOverrides)..where((e) => e.key.equals(key))).go()
      : into(emojiOverrides).insertOnConflictUpdate(EmojiOverrideRow(key: key, emoji: emoji));

  /// Soft delete (a tombstone) or, with null, undo it. Tombstones are purged by [purgeDeleted].
  Future<void> setDeleted(String id, DateTime? at) =>
      (update(recipes)..where((r) => r.id.equals(id))).write(RecipesCompanion(deletedAt: Value(at)));

  /// Hard-deletes recipes soft-deleted before [cutoff] (children go by cascade) and returns
  /// their local image file names, so the caller can delete the files.
  Future<List<String>> purgeDeleted(DateTime cutoff) => transaction(() async {
    final old = await (select(recipes)..where((r) => r.deletedAt.isSmallerThanValue(cutoff))).get();
    if (old.isEmpty) return const <String>[];
    final ids = [for (final r in old) r.id];
    for (final id in ids) {
      await customStatement('DELETE FROM recipe_search WHERE recipe_id = ?', [id]);
    }
    await (delete(recipes)..where((r) => r.id.isIn(ids))).go();
    return [for (final r in old) ?r.imagePath];
  });
}
