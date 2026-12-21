import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/db/database.dart';
import '../data/recipe.dart';
import '../data/translation.dart';
import 'backup_format.dart';

enum RestoreMode {
  /// By id: a recipe in the backup replaces the one on the phone only when its updated_at is
  /// newer. Plan entries, grocery items and aisle choices the phone doesn't have are added;
  /// settings fill in only what isn't set on the phone.
  merge,

  /// Everything on the phone is replaced by the backup (after a safety backup).
  replaceAll,
}

class RestoreResult {
  const RestoreResult({required this.added, required this.updated, required this.kept, this.safetyBackup});
  final int added; // recipes new to the phone
  final int updated; // recipes the backup's newer copy replaced
  final int kept; // recipes where the phone's copy was as new or newer
  final File? safetyBackup;
}

/// Exports and restores the whole collection. Secrets never pass through here: settings come
/// from [backupSettingKeys] in shared_preferences only, and secure storage is never touched.
class BackupService {
  BackupService({
    required this.db,
    required this.prefs,
    required this.imageDir,
    required this.safetyDir,
    required this.appVersion,
  });

  final AppDatabase db;
  final SharedPreferences prefs;
  final Directory imageDir;

  /// Where "Replace all" keeps its automatic safety backups (app storage, last [_safetyKeep]).
  final Directory safetyDir;
  final String appVersion;

  static const _safetyKeep = 3;
  static const lastBackupKey = 'backup_last_at';

  /// The last successful backup (manual or automatic), or null.
  DateTime? get lastBackupAt {
    final ms = prefs.getInt(lastBackupKey);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  /// Reads everything a backup holds from the DB and settings.
  Future<BackupContent> collect() async {
    await prefs.reload();
    final ids =
        await (db.selectOnly(db.recipes)
              ..addColumns([db.recipes.id])
              ..orderBy([OrderingTerm(expression: db.recipes.createdAt)]))
            .map((r) => r.read(db.recipes.id)!)
            .get();
    final recipes = <Recipe>[for (final id in ids) ?(await db.getRecipe(id))];
    final cookbooks = await (db.select(db.cookbooks)..orderBy([(c) => OrderingTerm(expression: c.position)])).get();
    final translations = await (db.select(
      db.recipeTranslations,
    )..orderBy([(t) => OrderingTerm(expression: t.recipeId), (t) => OrderingTerm(expression: t.lang)])).get();
    return BackupContent(
      recipes: recipes,
      translations: [
        for (final t in translations)
          BackupTranslation(t.recipeId, RecipeTranslation.fromJson(jsonDecode(t.payload) as Map<String, dynamic>)),
      ],
      planEntries: await (db.select(db.mealPlanEntries)..orderBy([(e) => OrderingTerm(expression: e.id)])).get(),
      groceryItems: await (db.select(db.groceryItems)..orderBy([(g) => OrderingTerm(expression: g.id)])).get(),
      aisleOverrides: await (db.select(db.aisleOverrides)..orderBy([(a) => OrderingTerm(expression: a.key)])).get(),
      emojiOverrides: await (db.select(db.emojiOverrides)..orderBy([(e) => OrderingTerm(expression: e.key)])).get(),
      nutritionMatches: await (db.select(db.nutritionMatches)..orderBy([(n) => OrderingTerm(expression: n.key)])).get(),
      cookbooks: cookbooks,
      cookbookRecipes: await (db.select(
        db.cookbookRecipes,
      )..orderBy([(m) => OrderingTerm(expression: m.cookbookId), (m) => OrderingTerm(expression: m.recipeId)])).get(),
      settings: cleanSettings({for (final k in backupSettingKeys) k: prefs.get(k)}),
      photos: {for (final r in recipes) ?r.imagePath, for (final c in cookbooks) ?c.coverPath},
    );
  }

  /// One cookbook to share with friends: the cookbook, its live recipes (without hearts) and
  /// their photos. No settings, plan, list or anything else.
  Future<BackupContent> collectCookbook(String cookbookId) async {
    final book = await (db.select(db.cookbooks)..where((c) => c.id.equals(cookbookId))).getSingle();
    final members =
        await (db.select(db.cookbookRecipes)
              ..where((m) => m.cookbookId.equals(cookbookId))
              ..orderBy([(m) => OrderingTerm(expression: m.addedAt)]))
            .get();
    final recipes = <Recipe>[
      for (final m in members)
        if (await db.getRecipe(m.recipeId) case final r? when r.deletedAt == null) r.copyWith(favourite: false),
    ];
    final ids = {for (final r in recipes) r.id};
    return BackupContent(
      recipes: recipes,
      translations: const [],
      planEntries: const [],
      groceryItems: const [],
      aisleOverrides: const [],
      emojiOverrides: const [],
      cookbooks: [book],
      cookbookRecipes: [
        for (final m in members)
          if (ids.contains(m.recipeId)) m,
      ],
      settings: const {},
      photos: {for (final r in recipes) ?r.imagePath, ?book.coverPath},
    );
  }

  /// Writes one cookbook as a `.sousbro` file for sharing. Not recorded as a backup.
  Future<BackupCounts> exportCookbook(String cookbookId, File out) async => writeBackup(
    out,
    await collectCookbook(cookbookId),
    imageDir: imageDir,
    appVersion: appVersion,
    schemaVersion: db.schemaVersion,
    kind: BackupKind.cookbook,
  );

  /// Writes a full backup to [out] and records the time as the last backup.
  Future<BackupCounts> exportTo(File out, {bool record = true}) async {
    final counts = await writeBackup(
      out,
      await collect(),
      imageDir: imageDir,
      appVersion: appVersion,
      schemaVersion: db.schemaVersion,
    );
    if (record) await recordBackup();
    return counts;
  }

  Future<void> recordBackup() => prefs.setInt(lastBackupKey, DateTime.now().toUtc().millisecondsSinceEpoch);

  Future<OpenedBackup> open(File file) => openBackup(file, currentSchema: db.schemaVersion);

  /// Restores a backup, or merges in a shared cookbook. A cookbook file is always merged and
  /// never touches settings or anything outside its recipes and its cookbook.
  Future<RestoreResult> restore(OpenedBackup backup, RestoreMode mode) async {
    final c = backup.content;
    final cookbookFile = backup.isCookbook;
    if (cookbookFile) mode = RestoreMode.merge;
    File? safety;
    if (mode == RestoreMode.replaceAll) safety = await _safetyBackup();

    // Photos first (new uuid names, so nothing on the phone is overwritten), then the DB.
    await imageDir.create(recursive: true);
    for (final name in c.photos) {
      final f = File('${imageDir.path}/$name');
      if (await f.exists()) continue;
      final bytes = backup.photo(name);
      if (bytes != null) await f.writeAsBytes(bytes, flush: true);
    }

    var added = 0, updated = 0, kept = 0;
    await db.transaction(() async {
      if (mode == RestoreMode.replaceAll) {
        await db.customStatement('DELETE FROM recipe_search');
        // Groups, ingredients, steps, translations and plan entries go by cascade.
        await db.delete(db.recipes).go();
        await db.delete(db.groceryItems).go();
        await db.delete(db.aisleOverrides).go();
        await db.delete(db.emojiOverrides).go();
        await db.delete(db.nutritionMatches).go();
        await db.delete(db.cookbooks).go(); // memberships by cascade
      }
      final local = {
        for (final r in await (db.selectOnly(
          db.recipes,
        )..addColumns([db.recipes.id, db.recipes.updatedAt, db.recipes.favourite])).get())
          r.read(db.recipes.id)!: (r.read(db.recipes.updatedAt)!, r.read(db.recipes.favourite)!),
      };
      for (final r in c.recipes) {
        final mine = local[r.id];
        if (mine == null) {
          added++;
        } else if (r.updatedAt.isAfter(mine.$1)) {
          updated++;
        } else {
          kept++;
          continue;
        }
        // A friend's newer copy never changes the user's own heart.
        await db.saveRecipe(cookbookFile && mine != null ? r.copyWith(favourite: mine.$2) : r);
      }
      // Cookbooks: by id, the newer one wins (ties keep the phone's). A shared one that's new
      // here goes to the end of the list.
      final books = {for (final b in await db.select(db.cookbooks).get()) b.id: b.updatedAt};
      var nextPosition = books.length;
      for (final b in c.cookbooks) {
        final mine = books[b.id];
        if (mine != null && !b.updatedAt.isAfter(mine)) continue;
        await db
            .into(db.cookbooks)
            .insertOnConflictUpdate(cookbookFile && mine == null ? b.copyWith(position: nextPosition++) : b);
      }
      for (final m in c.cookbookRecipes) {
        await db.into(db.cookbookRecipes).insert(m, mode: InsertMode.insertOrIgnore);
      }
      final have = {for (final t in await db.select(db.recipeTranslations).get()) (t.recipeId, t.lang): t.createdAt};
      for (final t in c.translations) {
        final mine = have[(t.recipeId, t.translation.lang)];
        if (mine == null || t.translation.createdAt.isAfter(mine)) await db.saveTranslation(t.recipeId, t.translation);
      }
      for (final e in c.planEntries) {
        await db.into(db.mealPlanEntries).insert(e, mode: InsertMode.insertOrIgnore);
      }
      for (final g in c.groceryItems) {
        await db.into(db.groceryItems).insert(g, mode: InsertMode.insertOrIgnore);
      }
      for (final a in c.aisleOverrides) {
        await db.into(db.aisleOverrides).insert(a, mode: InsertMode.insertOrIgnore);
      }
      for (final e in c.emojiOverrides) {
        await db.into(db.emojiOverrides).insert(e, mode: InsertMode.insertOrIgnore);
      }
      // Nutrition matches: by key, the newer one wins (ties keep the phone's).
      final matches = {for (final m in await db.select(db.nutritionMatches).get()) m.key: m.updatedAt};
      for (final n in c.nutritionMatches) {
        final mine = matches[n.key];
        if (mine == null || n.updatedAt.isAfter(mine)) await db.into(db.nutritionMatches).insertOnConflictUpdate(n);
      }
    });

    if (cookbookFile) return RestoreResult(added: added, updated: updated, kept: kept);
    await prefs.reload();
    if (mode == RestoreMode.replaceAll) {
      for (final k in backupSettingKeys) {
        await prefs.remove(k);
      }
    }
    for (final MapEntry(:key, :value) in c.settings.entries) {
      if (mode == RestoreMode.merge && prefs.containsKey(key)) continue;
      switch (value) {
        case final String v:
          await prefs.setString(key, v);
        case final bool v:
          await prefs.setBool(key, v);
        case final List<String> v:
          await prefs.setStringList(key, v);
      }
    }
    if (mode == RestoreMode.replaceAll) await _deleteUnusedPhotos();
    return RestoreResult(added: added, updated: updated, kept: kept, safetyBackup: safety);
  }

  /// A full backup in app storage before "Replace all", so a wrong file can be undone.
  Future<File> _safetyBackup() async {
    await safetyDir.create(recursive: true);
    final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(RegExp(r'[^0-9T]'), '');
    final f = File('${safetyDir.path}/safety-$stamp$backupExtension');
    await exportTo(f, record: false);
    final old = safetyDir.listSync().whereType<File>().where((f) => f.path.endsWith(backupExtension)).toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    for (final f in old.skip(_safetyKeep)) {
      await f.delete();
    }
    return f;
  }

  Future<void> _deleteUnusedPhotos() async {
    if (!await imageDir.exists()) return;
    final used = {
      for (final r in await (db.selectOnly(db.recipes)..addColumns([db.recipes.imagePath])).get())
        ?r.read(db.recipes.imagePath),
      ...await db.coverPaths(),
    };
    await for (final f in imageDir.list()) {
      if (f is File && !used.contains(f.uri.pathSegments.last)) await f.delete();
    }
  }
}
