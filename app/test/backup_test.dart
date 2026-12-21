import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/backup/auto_backup.dart';
import 'package:sousbro/backup/backup_format.dart';
import 'package:sousbro/backup/backup_service.dart';
import 'package:sousbro/data/db/database.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/data/translation.dart';

DateTime _t(String s) => DateTime.parse(s).toUtc();

Recipe _recipe(
  String id, {
  String title = 'Dal',
  String updated = '2026-03-01T10:00:00Z',
  String? image,
  String? method,
}) => Recipe(
  extractionMethod: method,
  id: id,
  title: title,
  servings: 4,
  ingredientGroups: const [
    IngredientGroup(
      name: 'Dal',
      items: [
        Ingredient(raw: '1 cup toor dal', quantity: 1, unit: 'cup', item: 'toor dal'),
        Ingredient(raw: '2-3 green chillies', quantity: 2, quantityMax: 3, item: 'green chillies'),
      ],
    ),
  ],
  steps: const [RecipeStep(text: 'Simmer.', timerSec: 600)],
  tags: const ['weeknight'],
  sourceUrl: 'https://blog.example/$id',
  sourceAuthor: '@cook.example',
  createdAt: _t('2026-01-01T10:00:00Z'),
  updatedAt: _t(updated),
  imagePath: image,
);

RecipeTranslation _hindi(String at) => RecipeTranslation(
  lang: 'hi',
  title: 'दाल',
  groupNames: const ['दाल'],
  ingredients: const [
    [
      Ingredient(raw: '1 कप तूर दाल', quantity: 1, unit: 'cup', item: 'तूर दाल'),
      Ingredient(raw: '2-3 हरी मिर्च', quantity: 2, quantityMax: 3, item: 'हरी मिर्च'),
    ],
  ],
  steps: const ['पकाएं।'],
  sourceHash: 'h1',
  promptVersion: 'p1',
  createdAt: _t(at),
);

class _Env {
  _Env(this.db, this.prefs, this.dir)
    : images = Directory('${dir.path}/images'),
      service = BackupService(
        db: db,
        prefs: prefs,
        imageDir: Directory('${dir.path}/images'),
        safetyDir: Directory('${dir.path}/safety'),
        appVersion: '0.4.0',
      );
  final AppDatabase db;
  final SharedPreferences prefs;
  final Directory dir;
  final Directory images;
  final BackupService service;
}

Future<_Env> _env(Map<String, Object> prefs) async {
  SharedPreferences.setMockInitialValues(prefs);
  final p = await SharedPreferences.getInstance();
  await p.reload();
  final dir = await Directory.systemTemp.createTemp('sousbro_backup');
  return _Env(AppDatabase(NativeDatabase.memory()), p, dir);
}

Future<void> _fill(_Env e) async {
  await e.images.create(recursive: true);
  await File('${e.images.path}/photo-1.jpg').writeAsBytes(List.generate(3000, (i) => i % 251));
  await e.db.saveRecipe(
    _recipe('r1', image: 'photo-1.jpg').copyWith(
      dietMark: 'nonveg',
      intro: RecipeIntro(
        text: 'A comforting dal.',
        tips: const ['Soak the dal first.'],
        model: 'gemini / gemini-flash-latest',
        promptVersion: 'intro-v1',
        createdAt: _t('2026-03-04T00:00:00Z'),
      ),
    ),
  );
  await e.db.saveRecipe(_recipe('r2', title: 'Poha', method: 'llm').copyWith(editedAt: _t('2026-03-02T00:00:00Z')));
  await e.db.saveRecipe(_recipe('r3', title: 'Old cake').copyWith(deletedAt: _t('2026-03-05T00:00:00Z')));
  await e.db.saveTranslation('r1', _hindi('2026-03-03T00:00:00Z'));
  await e.db
      .into(e.db.mealPlanEntries)
      .insert(
        MealPlanEntriesCompanion.insert(
          id: 'p1',
          day: '2026-03-09',
          slot: 'dinner',
          position: 0,
          recipeId: const Value('r1'),
          servings: const Value(2),
          createdAt: _t('2026-03-08T00:00:00Z'),
        ),
      );
  await e.db
      .into(e.db.mealPlanEntries)
      .insert(
        MealPlanEntriesCompanion.insert(
          id: 'p2',
          day: '2026-03-10',
          slot: 'lunch',
          position: 0,
          note: const Value('Leftovers'),
          createdAt: _t('2026-03-08T00:00:00Z'),
        ),
      );
  await e.db
      .into(e.db.groceryItems)
      .insert(
        GroceryItemsCompanion.insert(
          id: 'g1',
          name: 'Toor dal',
          key: 'toor dal',
          aisle: 'grains',
          amount: const Value('1 cup'),
          checked: const Value(true),
          sources: const Value('[{"id":"r1","title":"Dal"}]'),
          position: 0,
          createdAt: _t('2026-03-08T00:00:00Z'),
        ),
      );
  await e.db.into(e.db.aisleOverrides).insert(AisleOverridesCompanion.insert(key: 'paneer', aisle: 'dairy'));
  await e.db.setEmojiOverride('toor dal', '🟡');
  await e.db.setNutritionMatch('toor dal', 'toor-dal', source: 'user', now: _t('2026-03-01T00:00:00Z'));
  await e.db.setNutritionMatch('kokum', null, source: 'ai', now: _t('2026-03-02T00:00:00Z'));
  await File('${e.images.path}/cover-1.jpg').writeAsBytes(List.generate(500, (i) => i % 7));
  await e.db.setFavourite('r2', true);
  await e.db.createCookbook(id: 'cb1', name: 'Weeknights', emoji: '🍲', now: _t('2026-03-06T00:00:00Z'));
  await e.db.updateCookbook('cb1', coverPath: const Value('cover-1.jpg'));
  await e.db.createCookbook(id: 'cb2', name: 'Party', now: _t('2026-03-06T00:00:00Z'));
  await e.db.addToCookbooks(['r1', 'r2'], ['cb1'], now: _t('2026-03-07T00:00:00Z'));
}

/// Every table, setting and photo, as comparable JSON.
Future<String> _dump(_Env e) async {
  final files = (await e.service.collect()).toFiles();
  final photos = <String, String>{};
  if (e.images.existsSync()) {
    for (final f in e.images.listSync().whereType<File>()) {
      photos[f.uri.pathSegments.last] = base64Encode(f.readAsBytesSync());
    }
  }
  final search = await e.db.customSelect('SELECT recipe_id, title FROM recipe_search ORDER BY recipe_id, title').get();
  return jsonEncode({
    ...files,
    'photos': photos,
    'search': [for (final r in search) r.data],
  });
}

List<int> _zip(Map<String, Object?> files) {
  final a = Archive();
  files.forEach((name, v) => a.addFile(ArchiveFile.bytes(name, v is List<int> ? v : utf8.encode(jsonEncode(v)))));
  return ZipEncoder().encode(a);
}

Map<String, Object?> _manifest(int schema, {String format = backupFormat, int formatVersion = 1}) => {
  'format': format,
  'format_version': formatVersion,
  'app_version': '0.2.0',
  'schema_version': schema,
  'created_at': '2026-02-01T00:00:00.000Z',
  'counts': <String, int>{},
};

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  test('round trip: export, wipe, restore gives identical data', () async {
    final e = await _env({
      'app_theme': 'dark',
      'pantry_staples': ['salt', 'water'],
      'ai_provider': 'openRouter',
      'accent_color': 'saffron',
      'show_ingredient_emojis': false,
      'auto_write_intros': true,
      'show_nutrition': false,
      'nutrition_ai_match': false,
    });
    await _fill(e);
    final before = await _dump(e);
    final file = File('${e.dir.path}/out/${backupFileName(DateTime(2026, 3, 9))}');
    final counts = await e.service.exportTo(file);
    expect(file.path, endsWith('SousBro-backup-2026-03-09.sousbro'));
    expect(counts.recipes, 2);
    expect(counts.deletedRecipes, 1);
    expect(counts.photos, 2); // a recipe photo and a cookbook cover
    expect(e.service.lastBackupAt, isNotNull);

    // Wipe: a fresh DB, no photos, no settings.
    final fresh = await _env({});
    final opened = await fresh.service.open(file);
    expect(opened.manifest.appVersion, '0.4.0');
    expect(opened.counts.toJson(), counts.toJson());
    final result = await fresh.service.restore(opened, RestoreMode.replaceAll);
    await opened.close();
    expect(result.added, 3);
    expect(await _dump(fresh), before);
    final r2 = await fresh.db.getRecipe('r2');
    expect(r2!.needsCheck, isFalse); // edited state survives
    expect((await fresh.db.getRecipe('r3'))!.deletedAt, isNotNull); // soft-deleted state survives
    final r1 = (await fresh.db.getRecipe('r1'))!;
    expect(r1.dietMark, 'nonveg');
    expect(r1.intro!.tips, ['Soak the dal first.']);
    expect(await fresh.db.watchEmojiOverrides().first, {'toor dal': '🟡'});
    expect(fresh.prefs.getString('accent_color'), 'saffron');
    final matches = await fresh.db.watchNutritionMatches().first;
    expect(matches['toor dal']!.foodId, 'toor-dal');
    expect(matches['kokum']!.foodId, isNull);
    expect(opened.counts.nutritionMatches, 2);
    expect(fresh.prefs.getBool('show_nutrition'), isFalse);
    expect(opened.counts.cookbooks, 2);
    expect((await fresh.db.getRecipe('r2'))!.favourite, isTrue);
    final books = await fresh.db.watchCookbooks().first;
    expect(
      [for (final b in books) (b.name, b.count, b.coverPath)],
      [('Weeknights', 2, 'cover-1.jpg'), ('Party', 0, null)],
    );
  });

  test('replace all takes a safety backup first and drops photos nobody uses', () async {
    final e = await _env({});
    await _fill(e);
    final file = File('${e.dir.path}/b.sousbro');
    await e.service.exportTo(file);
    await File('${e.images.path}/stray.jpg').writeAsBytes([1, 2, 3]);
    await e.db.saveRecipe(_recipe('local-only'));
    final opened = await e.service.open(file);
    final result = await e.service.restore(opened, RestoreMode.replaceAll);
    await opened.close();
    expect(result.safetyBackup!.existsSync(), isTrue);
    expect(await e.db.getRecipe('local-only'), isNull);
    expect(File('${e.images.path}/stray.jpg').existsSync(), isFalse);
    // The safety backup holds what was replaced.
    final safety = await e.service.open(result.safetyBackup!);
    expect(safety.content.recipes.map((r) => r.id), contains('local-only'));
    await safety.close();
  });

  test('merge: by id, the newer updated_at wins; local-only data and set settings stay', () async {
    final src = await _env({'unit_system': 'us', 'app_theme': 'dark'});
    await src.db.saveRecipe(_recipe('a', title: 'Backup A (older)', updated: '2026-01-01T00:00:00Z'));
    await src.db.saveRecipe(_recipe('b', title: 'Backup B (newer)', updated: '2026-05-01T00:00:00Z'));
    await src.db.saveRecipe(_recipe('c', title: 'Backup C (same time)', updated: '2026-03-01T00:00:00Z'));
    await src.db.saveRecipe(_recipe('d', title: 'Only in backup'));
    await src.db.saveTranslation('b', _hindi('2026-05-02T00:00:00Z'));
    final file = File('${src.dir.path}/b.sousbro');
    await src.service.exportTo(file);

    final dst = await _env({'app_theme': 'light'});
    await dst.db.saveRecipe(_recipe('a', title: 'Phone A (newer)', updated: '2026-02-01T00:00:00Z'));
    await dst.db.saveRecipe(_recipe('b', title: 'Phone B (older)', updated: '2026-04-01T00:00:00Z'));
    await dst.db.saveRecipe(_recipe('c', title: 'Phone C (same time)', updated: '2026-03-01T00:00:00Z'));
    await dst.db.saveRecipe(_recipe('e', title: 'Only on phone'));
    final opened = await dst.service.open(file);
    final result = await dst.service.restore(opened, RestoreMode.merge);
    await opened.close();

    expect((result.added, result.updated, result.kept), (1, 1, 2));
    expect((await dst.db.getRecipe('a'))!.title, 'Phone A (newer)');
    expect((await dst.db.getRecipe('b'))!.title, 'Backup B (newer)');
    expect((await dst.db.getRecipe('c'))!.title, 'Phone C (same time)');
    expect((await dst.db.getRecipe('d'))!.title, 'Only in backup');
    expect((await dst.db.getRecipe('e'))!.title, 'Only on phone');
    expect((await dst.db.getTranslations('b')).single.lang, 'hi');
    expect(dst.prefs.getString('app_theme'), 'light'); // set on the phone: kept
    expect(dst.prefs.getString('unit_system'), 'us'); // not set: filled in
    expect(result.safetyBackup, isNull);
  });

  group('rejected safely', () {
    late _Env e;
    setUp(() async {
      e = await _env({});
      await e.db.saveRecipe(_recipe('keep'));
    });

    Future<String> reject(List<int> bytes) async {
      final f = File('${e.dir.path}/bad.sousbro')..writeAsBytesSync(bytes);
      try {
        await e.service.open(f);
      } on BackupException catch (err) {
        expect((await e.db.getRecipe('keep'))!.title, 'Dal'); // nothing touched
        return err.message;
      }
      fail('accepted a bad file');
    }

    test('random bytes, an empty file and a plain text file', () async {
      expect(await reject(List.generate(500, (i) => (i * 37) % 256)), damagedMessage);
      expect(await reject([]), damagedMessage);
      expect(await reject(utf8.encode('PK not really a zip')), damagedMessage);
    });

    test('a zip from something else, or without a manifest', () async {
      expect(await reject(_zip({'readme.txt': 'hi'})), damagedMessage);
      expect(
        await reject(_zip({'manifest.json': _manifest(4, format: 'other-app'), 'recipes.json': []})),
        damagedMessage,
      );
      expect(await reject(_zip({'manifest.json': _manifest(4)})), damagedMessage); // no recipes.json
    });

    test('a truncated backup', () async {
      await _fill(e);
      final f = File('${e.dir.path}/good.sousbro');
      await e.service.exportTo(f);
      final bytes = f.readAsBytesSync();
      expect(await reject(bytes.sublist(0, bytes.length ~/ 2)), damagedMessage);
    });

    test('broken recipe JSON', () async {
      expect(
        await reject(
          _zip({
            'manifest.json': _manifest(4),
            'recipes.json': [
              {'title': 'no id'},
            ],
          }),
        ),
        damagedMessage,
      );
    });

    test('a newer backup is refused with a clear message', () async {
      final msg = await reject(_zip({'manifest.json': _manifest(99), 'recipes.json': []}));
      expect(msg, contains('newer version of SousBro'));
      expect(
        await reject(_zip({'manifest.json': _manifest(6, formatVersion: backupFormatVersion + 1), 'recipes.json': []})),
        contains('newer version'),
      );
    });

    test('photo names that try to leave the photo folder are ignored', () async {
      final r = recipeToBackupJson(_recipe('x'))..['image_path'] = '../../evil.jpg';
      final f = File('${e.dir.path}/slip.sousbro')
        ..writeAsBytesSync(
          _zip({
            'manifest.json': _manifest(4),
            'recipes.json': [r],
            'images/../../evil.jpg': [1, 2, 3],
          }),
        );
      final opened = await e.service.open(f);
      expect(opened.content.recipes.single.imagePath, isNull);
      expect(opened.content.photos, isEmpty);
      await e.service.restore(opened, RestoreMode.merge);
      await opened.close();
      expect(File('${e.dir.path}/evil.jpg').existsSync(), isFalse);
    });
  });

  test('secrets are never in the archive', () async {
    const secret = 'AIzaSy-THIS-IS-A-SECRET-KEY';
    final e = await _env({
      // Not allowlisted: must not be exported even if something ever wrote it here.
      'ai_api_key_gemini': secret,
      'some_token': secret,
      // A base URL carrying credentials is dropped.
      'ai_custom_base_url': 'https://user:$secret@llm.example/v1?key=$secret',
      'ai_provider': 'custom',
    });
    await _fill(e);
    final f = File('${e.dir.path}/s.sousbro');
    await e.service.exportTo(f);
    final archive = ZipDecoder().decodeBytes(f.readAsBytesSync());
    for (final entry in archive) {
      final text = latin1.decode(entry.readBytes()!);
      expect(text.contains('SECRET'), isFalse, reason: entry.name);
    }
    final settings = jsonDecode(utf8.decode(archive.findFile('settings.json')!.readBytes()!)) as Map;
    expect(settings.keys, unorderedEquals(['ai_provider']));
    // A clean custom URL is kept.
    expect(cleanSettings({'ai_custom_base_url': 'https://llm.example/v1'}), hasLength(1));
    // The backup code never reads secure storage.
    for (final src in Directory('lib/backup').listSync().whereType<File>()) {
      expect(src.readAsStringSync().contains('secure_storage'), isFalse, reason: src.path);
    }
  });

  test('a v3-era backup (no meal plan or grocery data) is migrated', () async {
    final r = recipeToBackupJson(_recipe('old'))
      ..remove('edited_at')
      ..remove('image_path');
    final f = File('${Directory.systemTemp.createTempSync().path}/v3.sousbro')
      ..writeAsBytesSync(
        _zip({
          'manifest.json': _manifest(3),
          'recipes.json': [r],
          'translations.json': [
            {'recipe_id': 'old', 'translation': _hindi('2026-02-01T00:00:00Z').toJson()},
          ],
          'settings.json': {'app_theme': 'amoled'},
        }),
      );
    final e = await _env({});
    final opened = await e.service.open(f);
    expect(opened.manifest.schemaVersion, 3);
    expect(opened.counts.planEntries, 0);
    await e.service.restore(opened, RestoreMode.replaceAll);
    await opened.close();
    expect((await e.db.getRecipe('old'))!.title, 'Dal');
    expect((await e.db.getTranslations('old')).single.title, 'दाल');
    expect(e.prefs.getString('app_theme'), 'amoled');
    // And a v1-era one (no translations either) still opens.
    expect(migrateBackupFiles({'recipes.json': []}, 1)['translations.json'], isEmpty);
  });

  test('a format-1 (schema 4) backup restores: no diet marks, intros or emoji choices', () async {
    final r = recipeToBackupJson(_recipe('v4'))
      ..remove('diet_mark')
      ..remove('intro');
    final f = File('${Directory.systemTemp.createTempSync().path}/v4.sousbro')
      ..writeAsBytesSync(
        _zip({
          'manifest.json': _manifest(4),
          'recipes.json': [r],
          'translations.json': [],
          'meal_plan.json': [],
          'grocery.json': [],
          'aisle_overrides.json': [
            {'key': 'paneer', 'aisle': 'dairy'},
          ],
          'settings.json': {'app_theme': 'dark'},
        }),
      );
    final e = await _env({});
    final opened = await e.service.open(f);
    expect(opened.manifest.formatVersion, 1);
    expect(opened.counts.emojiOverrides, 0);
    await e.service.restore(opened, RestoreMode.merge);
    await opened.close();
    final got = (await e.db.getRecipe('v4'))!;
    expect(got.title, 'Dal');
    expect(got.dietMark, isNull);
    expect(got.intro, isNull);
    expect(await e.db.watchEmojiOverrides().first, isEmpty);
  });

  test('a format-2 (schema 5) backup restores: no nutrition matches; merge keeps the newer match', () async {
    final f = File('${Directory.systemTemp.createTempSync().path}/v5.sousbro')
      ..writeAsBytesSync(
        _zip({
          'manifest.json': _manifest(5, formatVersion: 2),
          'recipes.json': [recipeToBackupJson(_recipe('v5'))],
          'emoji_overrides.json': [
            {'key': 'paneer', 'emoji': '🧀'},
          ],
        }),
      );
    final e = await _env({});
    final opened = await e.service.open(f);
    expect(opened.manifest.formatVersion, 2);
    expect(opened.counts.nutritionMatches, 0);
    await e.service.restore(opened, RestoreMode.merge);
    await opened.close();
    expect((await e.db.getRecipe('v5'))!.title, 'Dal');
    expect(await e.db.watchEmojiOverrides().first, {'paneer': '🧀'});
    expect(await e.db.watchNutritionMatches().first, isEmpty);

    // A format-3 file: by key, the newer updated_at wins; bad rows are dropped.
    await e.db.setNutritionMatch('paneer', 'paneer', source: 'user', now: _t('2026-05-01T00:00:00Z'));
    await e.db.setNutritionMatch('besan', 'besan', source: 'user', now: _t('2026-05-01T00:00:00Z'));
    final g = File('${Directory.systemTemp.createTempSync().path}/v6.sousbro')
      ..writeAsBytesSync(
        _zip({
          'manifest.json': _manifest(6, formatVersion: 3),
          'recipes.json': [],
          'nutrition_matches.json': [
            {'key': 'paneer', 'food_id': 'ricotta', 'source': 'user', 'updated_at': '2026-04-01T00:00:00.000Z'},
            {'key': 'besan', 'food_id': 'atta', 'source': 'user', 'updated_at': '2026-06-01T00:00:00.000Z'},
            {'key': 'kokum', 'food_id': null, 'source': 'ai', 'updated_at': '2026-06-01T00:00:00.000Z'},
            {'key': 'evil', 'food_id': 3, 'source': 'user', 'updated_at': '2026-06-01T00:00:00.000Z'},
            {'key': 'odd', 'food_id': 'onion', 'source': 'guess', 'updated_at': '2026-06-01T00:00:00.000Z'},
          ],
        }),
      );
    final o2 = await e.service.open(g);
    expect(o2.counts.nutritionMatches, 3);
    await e.service.restore(o2, RestoreMode.merge);
    await o2.close();
    final m = await e.db.watchNutritionMatches().first;
    expect(m.map((k, v) => MapEntry(k, v.foodId)), {'paneer': 'paneer', 'besan': 'atta', 'kokum': null});
  });

  test('format 4: AI-created recipes and Preferences round-trip; the banner stays', () async {
    final e = await _env({
      'pref_diet': 'jain',
      'pref_avoid': ['peanuts', 'mushrooms'],
    });
    final ai = Recipe(
      id: 'ai1',
      title: 'Bro palak paneer',
      ingredientGroups: const [
        IngredientGroup(
          items: [Ingredient(raw: '200 g paneer', quantity: 200, unit: 'g', item: 'paneer')],
        ),
      ],
      steps: const [RecipeStep(text: 'Cook.')],
      sourcePlatform: 'sousbro-ai',
      extractionMethod: 'ai_generated',
      createdAt: _t('2026-12-01T00:00:00Z'),
      updatedAt: _t('2026-12-01T00:00:00Z'),
    );
    await e.db.saveRecipe(ai);
    final file = File('${e.dir.path}/out/b.sousbro');
    await e.service.exportTo(file);
    final fresh = await _env({});
    final opened = await fresh.service.open(file);
    expect(opened.manifest.formatVersion, backupFormatVersion);
    await fresh.service.restore(opened, RestoreMode.replaceAll);
    await opened.close();
    final back = (await fresh.db.getRecipe('ai1'))!;
    expect(back.extractionMethod, 'ai_generated');
    expect(back.sourceUrl, isNull);
    expect(back.sourcePlatform, 'sousbro-ai');
    expect(back.needsCheck, isTrue);
    expect(fresh.prefs.getString('pref_diet'), 'jain');
    expect(fresh.prefs.getStringList('pref_avoid'), ['peanuts', 'mushrooms']);
  });

  test('a format-3 backup restores: no Preferences, and no recipe can claim to be AI-created', () async {
    final forged = recipeToBackupJson(_recipe('v3'))..['extraction_method'] = 'ai_generated';
    final f = File('${Directory.systemTemp.createTempSync().path}/f3.sousbro')
      ..writeAsBytesSync(
        _zip({
          'manifest.json': _manifest(6, formatVersion: 3),
          'recipes.json': [forged, recipeToBackupJson(_recipe('v3b', method: 'llm'))],
        }),
      );
    final e = await _env({});
    final opened = await e.service.open(f);
    expect(opened.manifest.formatVersion, 3);
    await e.service.restore(opened, RestoreMode.merge);
    await opened.close();
    expect((await e.db.getRecipe('v3'))!.extractionMethod, isNull);
    expect((await e.db.getRecipe('v3b'))!.extractionMethod, 'llm');
    expect(e.prefs.getString('pref_diet'), isNull);
    expect(e.prefs.getStringList('pref_avoid'), isNull);
  });

  test('a damaged intro or unknown diet mark is dropped, the recipe kept', () {
    final j = recipeToBackupJson(_recipe('x'))
      ..['diet_mark'] = 'pescatarian'
      ..['intro'] = {'text': 42};
    final r = recipeFromBackupJson(j);
    expect(r.title, 'Dal');
    expect(r.dietMark, isNull);
    expect(r.intro, isNull);
  });

  group('automatic backups', () {
    test('keep the newest N, never touch other files', () {
      final names = [
        'SousBro-backup-2026-03-01.sousbro',
        'SousBro-backup-2026-03-08.sousbro',
        'notes.txt',
        'SousBro-backup-2026-03-15.sousbro',
        'SousBro-backup-2026-02-22.sousbro',
      ];
      expect(backupsToDelete(names, 2), ['SousBro-backup-2026-03-01.sousbro', 'SousBro-backup-2026-02-22.sousbro']);
      expect(backupsToDelete(names, 5), isEmpty);
    });

    test('stale after 14 days or when there was never one', () {
      final now = _t('2026-03-20T00:00:00Z');
      expect(backupIsStale(null, now), isTrue);
      expect(backupIsStale(_t('2026-03-07T00:00:00Z'), now), isFalse);
      expect(backupIsStale(_t('2026-03-05T23:00:00Z'), now), isTrue);
    });
  });

  group('shared cookbooks', () {
    Future<File> shareFrom(_Env src, String id) async {
      final f = File('${src.dir.path}/share/SousBro-cookbook.sousbro');
      await src.service.exportCookbook(id, f);
      return f;
    }

    test('a cookbook file holds only that cookbook, its live recipes and their photos', () async {
      final src = await _env({'app_theme': 'dark', 'ai_provider': 'openRouter'});
      await _fill(src);
      await src.db.addToCookbooks(['r3'], ['cb1']); // soft-deleted: never shared
      final f = await shareFrom(src, 'cb1');
      final archive = ZipDecoder().decodeBytes(f.readAsBytesSync());
      final names = {for (final a in archive) a.name};
      expect(
        names,
        containsAll(['manifest.json', 'recipes.json', 'cookbooks.json', 'images/photo-1.jpg', 'images/cover-1.jpg']),
      );
      final manifest = jsonDecode(utf8.decode(archive.findFile('manifest.json')!.readBytes()!)) as Map;
      expect(manifest['kind'], 'cookbook');
      final recipes = jsonDecode(utf8.decode(archive.findFile('recipes.json')!.readBytes()!)) as List;
      expect([for (final r in recipes) r['id']], ['r1', 'r2']);
      expect(recipes.every((r) => r['favourite'] == false), isTrue, reason: "the sender's hearts stay theirs");
      final settings = jsonDecode(utf8.decode(archive.findFile('settings.json')!.readBytes()!)) as Map;
      expect(settings, isEmpty);
      for (final empty in ['meal_plan.json', 'grocery.json', 'translations.json', 'nutrition_matches.json']) {
        expect(jsonDecode(utf8.decode(archive.findFile(empty)!.readBytes()!)), isEmpty, reason: empty);
      }
    });

    test('importing merges: recipes and cookbook added, nothing else touched, my hearts kept', () async {
      final src = await _env({});
      await _fill(src);
      final f = await shareFrom(src, 'cb1');

      final dst = await _env({'app_theme': 'light'});
      // The friend already has r2 (older copy, hearted) and a cookbook of their own.
      await dst.db.saveRecipe(_recipe('r2', title: 'My old Poha', updated: '2026-01-01T00:00:00Z'));
      await dst.db.setFavourite('r2', true);
      await dst.db.saveRecipe((await dst.db.getRecipe('r2'))!.copyWith(updatedAt: _t('2026-01-01T00:00:00Z')));
      await dst.db.createCookbook(id: 'mine', name: 'Mine');
      await dst.db
          .into(dst.db.mealPlanEntries)
          .insert(
            MealPlanEntriesCompanion.insert(
              id: 'keep',
              day: '2026-03-09',
              slot: 'lunch',
              position: 0,
              createdAt: _t('2026-03-01T00:00:00Z'),
            ),
          );

      final opened = await dst.service.open(f);
      expect(opened.isCookbook, isTrue);
      expect((opened.cookbook!.name, opened.counts.recipes, opened.counts.photos), ('Weeknights', 2, 2));
      // Even "Replace all" can't wipe the phone with a cookbook file.
      final r = await dst.service.restore(opened, RestoreMode.replaceAll);
      await opened.close();

      expect((r.added, r.updated, r.kept, r.safetyBackup), (1, 1, 0, null));
      expect((await dst.db.getRecipe('r2'))!.title, 'Poha');
      expect((await dst.db.getRecipe('r2'))!.favourite, isTrue, reason: 'my heart stays');
      expect((await dst.db.getRecipe('r1'))!.favourite, isFalse);
      final books = await dst.db.watchCookbooks().first;
      expect([for (final b in books) (b.name, b.position, b.count)], [('Mine', 0, 0), ('Weeknights', 1, 2)]);
      expect(File('${dst.images.path}/cover-1.jpg').existsSync(), isTrue);
      expect(File('${dst.images.path}/photo-1.jpg').existsSync(), isTrue);
      expect(await dst.db.select(dst.db.mealPlanEntries).get(), hasLength(1));
      expect(dst.prefs.getString('app_theme'), 'light');

      // Importing the same file again changes nothing.
      final again = await dst.service.open(f);
      final r2 = await dst.service.restore(again, RestoreMode.merge);
      await again.close();
      expect((r2.added, r2.updated, r2.kept), (0, 0, 2));
      expect(await dst.db.watchCookbooks().first, hasLength(2));
    });

    test('a full backup is not a cookbook (the open-file screen refuses it)', () async {
      final src = await _env({});
      await _fill(src);
      final f = File('${src.dir.path}/full.sousbro');
      await src.service.exportTo(f);
      final opened = await src.service.open(f);
      expect((opened.isCookbook, opened.cookbook), (false, null));
      await opened.close();
    });

    test('hostile cookbook files are refused or cleaned', () async {
      final e = await _env({});
      final book = {
        'id': 'cb',
        'name': 'Evil',
        'emoji': 'x' * 40,
        'cover_path': '../../shared_prefs/evil.xml',
        'position': 0,
        'created_at': '2026-01-01T00:00:00.000Z',
        'updated_at': '2026-01-01T00:00:00.000Z',
      };
      Future<OpenedBackup> open(Map<String, Object?> files) {
        final f = File('${Directory.systemTemp.createTempSync().path}/c.sousbro')..writeAsBytesSync(_zip(files));
        return e.service.open(f);
      }

      final manifest = {..._manifest(7, formatVersion: 5), 'kind': 'cookbook'};
      // Two cookbooks in a cookbook file, an unknown kind, a cookbook kind in an old format.
      for (final files in [
        {
          'manifest.json': manifest,
          'recipes.json': [],
          'cookbooks.json': [
            book,
            {...book, 'id': 'cb2'},
          ],
        },
        {
          'manifest.json': {...manifest, 'kind': 'everything'},
          'recipes.json': [],
          'cookbooks.json': [book],
        },
        {
          'manifest.json': {..._manifest(6, formatVersion: 4), 'kind': 'cookbook'},
          'recipes.json': [],
        },
        {
          'manifest.json': manifest,
          'recipes.json': [],
          'cookbooks.json': [
            {...book, 'name': '  '},
          ],
        },
      ]) {
        await expectLater(open(files), throwsA(isA<BackupException>()));
      }

      // Bad cover path and emoji are dropped; links to recipes not in the cookbook, settings and
      // other data are ignored.
      final opened = await open({
        'manifest.json': manifest,
        'recipes.json': [recipeToBackupJson(_recipe('in')), recipeToBackupJson(_recipe('stowaway'))],
        'cookbooks.json': [book],
        'cookbook_recipes.json': [
          {'cookbook_id': 'cb', 'recipe_id': 'in', 'added_at': '2026-01-02T00:00:00.000Z'},
          {'cookbook_id': 'cb', 'recipe_id': 'nowhere', 'added_at': '2026-01-02T00:00:00.000Z'},
        ],
        'settings.json': {'app_theme': 'dark', 'ai_custom_base_url': 'https://x.example'},
        'grocery.json': [
          {
            'id': 'g',
            'name': 'x',
            'key': 'x',
            'aisle': 'a',
            'checked': false,
            'manual': true,
            'position': 0,
            'created_at': '2026-01-01T00:00:00.000Z',
          },
        ],
        '../evil.txt': [1, 2, 3],
      });
      expect(opened.cookbook!.coverPath, isNull);
      expect(opened.cookbook!.emoji, isNull);
      expect(opened.content.recipes.map((r) => r.id), ['in']);
      expect(opened.content.settings, isEmpty);
      expect(opened.content.groceryItems, isEmpty);
      await e.service.restore(opened, RestoreMode.merge);
      await opened.close();
      expect(await e.db.getRecipe('stowaway'), isNull);
      expect(await e.db.select(e.db.groceryItems).get(), isEmpty);
      expect(e.prefs.getString('app_theme'), isNull);
    });

    test('a format-4 (schema 6) backup restores: no cookbooks, no hearts', () async {
      final f = File('${Directory.systemTemp.createTempSync().path}/v6.sousbro')
        ..writeAsBytesSync(
          _zip({
            'manifest.json': _manifest(6, formatVersion: 4),
            'recipes.json': [recipeToBackupJson(_recipe('old'))..remove('favourite')],
            'settings.json': {
              'hidden_smart_cookbooks': ['smart:veg'],
            }, // unknown then, still allowlisted now
          }),
        );
      final e = await _env({});
      final opened = await e.service.open(f);
      expect((opened.isCookbook, opened.counts.cookbooks), (false, 0));
      await e.service.restore(opened, RestoreMode.merge);
      await opened.close();
      expect((await e.db.getRecipe('old'))!.favourite, isFalse);
      expect(await e.db.watchCookbooks().first, isEmpty);
    });
  });
}
