import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/data/db/database.dart';

import 'generated_migrations/schema.dart';
import 'generated_migrations/schema_v1.dart' as v1;

void main() {
  late SchemaVerifier verifier;

  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    verifier = SchemaVerifier(GeneratedHelper());
  });

  test('v1 -> v2 matches the v2 schema', () async {
    final connection = await verifier.startAt(1);
    final db = AppDatabase(connection);
    await verifier.migrateAndValidate(db, 2);
    await db.close();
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
}
