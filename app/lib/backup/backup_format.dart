/// The `.sousbro` backup file: a zip with a manifest, one JSON file per kind of data and the
/// recipes' local photos. It never holds API keys or other secrets: settings come from an
/// allowlist of non-secret shared_preferences keys, and secure storage is never read.
///
/// Layout (format 5; format 4 had no cookbooks or favourites; format 3 had no AI-created recipes (extraction_method "ai_generated") or
/// Preferences settings, format 2 also no nutrition_matches.json, format 1 also no diet_mark,
/// intro or emoji_overrides.json):
///   manifest.json        {format, format_version, kind, app_version, schema_version, created_at, counts}
///                        kind: "full" (absent in formats 1-4) or "cookbook" (one shared cookbook)
///   recipes.json         [Recipe JSON + extraction_method, edited_at, image_path, diet_mark, intro, favourite],
///                        tombstones too
///   translations.json    [{recipe_id, translation}]            (schema >= 3)
///   meal_plan.json       [{id, day, slot, position, recipe_id, note, servings, created_at}] (>= 4)
///   grocery.json         [{id, name, key, aisle, amount, checked, manual, sources, position, created_at}] (>= 4)
///   aisle_overrides.json [{key, aisle}]                        (>= 4)
///   emoji_overrides.json [{key, emoji}]                        (>= 5)
///   nutrition_matches.json [{key, food_id, source, updated_at}] (>= 6)
///   cookbooks.json       [{id, name, emoji, cover_path, position, created_at, updated_at}] (>= 7)
///   cookbook_recipes.json [{cookbook_id, recipe_id, added_at}] (>= 7)
///   settings.json        {key: value}, allowlisted keys only
///   `images/<name>`      local recipe photos and picked cookbook covers (image_path, cover_path)
///
/// A cookbook file (kind "cookbook", shared with friends) holds one cookbook, its live recipes
/// (no favourites) and their photos; every other file is empty. It's only ever merged in, and
/// never touches settings, the plan or the grocery list.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';

import '../data/db/database.dart';
import '../data/diet_mark.dart';
import '../data/recipe.dart';
import '../data/translation.dart';

const backupFormat = 'sousbro-backup';
const backupFormatVersion = 5;

/// manifest `kind`: a whole collection, or one cookbook shared with friends.
enum BackupKind { full, cookbook }

const backupExtension = '.sousbro';

/// Caps that keep a hostile or broken file from filling memory or storage.
const _maxJsonBytes = 64 * 1024 * 1024;
const _maxImageBytes = 25 * 1024 * 1024;
const _maxTotalBytes = 2 * 1024 * 1024 * 1024;
const _maxEntries = 50000;

/// "SousBro-backup-2026-12-21.sousbro", in local time.
String backupFileName(DateTime at) {
  String two(int v) => v.toString().padLeft(2, '0');
  final d = at.toLocal();
  return 'SousBro-backup-${d.year}-${two(d.month)}-${two(d.day)}$backupExtension';
}

/// A photo file name as ImageStore makes them. Anything else in images/ is ignored.
final _imageName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
bool isSafeImageName(String name) => _imageName.hasMatch(name) && !name.contains('..');

/// Why a backup can't be read or restored, in words for people.
class BackupException implements Exception {
  const BackupException(this.message);
  final String message;
  @override
  String toString() => 'BackupException: $message';
}

const damagedMessage = "This file is damaged or isn't a SousBro backup.";

// ---------------------------------------------------------------------------------------------
// Settings: only these keys go into a backup, and only these come back from one.

enum _Kind { string, bool, stringList }

const _settingKinds = <String, _Kind>{
  'ai_provider': _Kind.string,
  'ai_model_gemini': _Kind.string,
  'ai_model_openRouter': _Kind.string,
  'ai_model_custom': _Kind.string,
  'ai_custom_base_url': _Kind.string,
  'ai_fallback_order': _Kind.stringList,
  'ai_gemini_fallback_models': _Kind.stringList,
  'ai_allow_paid_fallbacks': _Kind.bool,
  'auto_translate_language': _Kind.string,
  'video_auto_update': _Kind.bool,
  'update_auto_check': _Kind.bool,
  'app_theme': _Kind.string,
  'unit_system': _Kind.string,
  'pantry_staples': _Kind.stringList,
  'show_ingredient_emojis': _Kind.bool,
  'accent_color': _Kind.string,
  'auto_write_intros': _Kind.bool,
  'show_nutrition': _Kind.bool,
  'show_kcal_on_cards': _Kind.bool,
  'nutrition_ai_match': _Kind.bool,
  'pref_diet': _Kind.string,
  'pref_avoid': _Kind.stringList,
  'hidden_smart_cookbooks': _Kind.stringList,
  'discover_show': _Kind.bool,
  'discover_languages': _Kind.stringList,
};

/// The allowlisted keys (for tests and the restore that clears them).
Iterable<String> get backupSettingKeys => _settingKinds.keys;

/// Keeps allowlisted keys with the right type. A custom base URL with a user name, password,
/// query or fragment is dropped: some providers take a key there, and keys never go in a backup.
Map<String, Object> cleanSettings(Map<String, Object?> raw) {
  final out = <String, Object>{};
  for (final MapEntry(:key, :value) in raw.entries) {
    final ok = switch (_settingKinds[key]) {
      _Kind.string => value is String,
      _Kind.bool => value is bool,
      _Kind.stringList => value is List && value.every((v) => v is String),
      null => false,
    };
    if (!ok) continue;
    if (key == 'ai_custom_base_url' && !_safeBaseUrl(value! as String)) continue;
    out[key] = value is List ? List<String>.from(value) : value!;
  }
  return out;
}

bool _safeBaseUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  return uri != null && uri.userInfo.isEmpty && !uri.hasQuery && !uri.hasFragment;
}

// ---------------------------------------------------------------------------------------------
// Content

class BackupCounts {
  const BackupCounts({
    required this.recipes,
    required this.deletedRecipes,
    required this.translations,
    required this.planEntries,
    required this.groceryItems,
    required this.aisleOverrides,
    required this.emojiOverrides,
    this.nutritionMatches = 0,
    this.cookbooks = 0,
    required this.photos,
    required this.settings,
  });

  final int recipes; // not deleted
  final int deletedRecipes;
  final int translations;
  final int planEntries;
  final int groceryItems;
  final int aisleOverrides;
  final int emojiOverrides;
  final int nutritionMatches;
  final int cookbooks;
  final int photos;
  final int settings;

  Map<String, int> toJson() => {
    'recipes': recipes,
    'deleted_recipes': deletedRecipes,
    'translations': translations,
    'meal_plan_entries': planEntries,
    'grocery_items': groceryItems,
    'aisle_overrides': aisleOverrides,
    'emoji_overrides': emojiOverrides,
    'nutrition_matches': nutritionMatches,
    'cookbooks': cookbooks,
    'photos': photos,
    'settings': settings,
  };
}

class BackupTranslation {
  const BackupTranslation(this.recipeId, this.translation);
  final String recipeId;
  final RecipeTranslation translation;
}

/// Everything a backup holds except the photo bytes.
class BackupContent {
  const BackupContent({
    required this.recipes,
    required this.translations,
    required this.planEntries,
    required this.groceryItems,
    required this.aisleOverrides,
    required this.emojiOverrides,
    this.nutritionMatches = const [],
    this.cookbooks = const [],
    this.cookbookRecipes = const [],
    required this.settings,
    required this.photos,
  });

  final List<Recipe> recipes;
  final List<BackupTranslation> translations;
  final List<PlanEntryRow> planEntries;
  final List<GroceryRow> groceryItems;
  final List<AisleOverrideRow> aisleOverrides;
  final List<EmojiOverrideRow> emojiOverrides;
  final List<NutritionMatchRow> nutritionMatches;
  final List<CookbookRow> cookbooks;
  final List<CookbookRecipeRow> cookbookRecipes;
  final Map<String, Object> settings;

  /// Photo file names (recipe photos and picked covers) (in the archive when reading one, on disk when writing one).
  final Set<String> photos;

  BackupCounts get counts => BackupCounts(
    recipes: recipes.where((r) => r.deletedAt == null).length,
    deletedRecipes: recipes.where((r) => r.deletedAt != null).length,
    translations: translations.length,
    planEntries: planEntries.length,
    groceryItems: groceryItems.length,
    aisleOverrides: aisleOverrides.length,
    emojiOverrides: emojiOverrides.length,
    nutritionMatches: nutritionMatches.length,
    cookbooks: cookbooks.length,
    photos: photos.length,
    settings: settings.length,
  );

  /// One canonical JSON tree per file name (also used by tests to compare two snapshots).
  Map<String, Object?> toFiles() => {
    'recipes.json': [for (final r in recipes) recipeToBackupJson(r)],
    'translations.json': [
      for (final t in translations) {'recipe_id': t.recipeId, 'translation': t.translation.toJson()},
    ],
    'meal_plan.json': [for (final e in planEntries) _planToJson(e)],
    'grocery.json': [for (final g in groceryItems) _groceryToJson(g)],
    'aisle_overrides.json': [
      for (final a in aisleOverrides) {'key': a.key, 'aisle': a.aisle},
    ],
    'emoji_overrides.json': [
      for (final e in emojiOverrides) {'key': e.key, 'emoji': e.emoji},
    ],
    'nutrition_matches.json': [
      for (final n in nutritionMatches)
        {'key': n.key, 'food_id': n.foodId, 'source': n.source, 'updated_at': _iso(n.updatedAt)},
    ],
    'cookbooks.json': [for (final c in cookbooks) _cookbookToJson(c)],
    'cookbook_recipes.json': [
      for (final m in cookbookRecipes)
        {'cookbook_id': m.cookbookId, 'recipe_id': m.recipeId, 'added_at': _iso(m.addedAt)},
    ],
    'settings.json': settings,
  };
}

Map<String, Object?> _cookbookToJson(CookbookRow c) => {
  'id': c.id,
  'name': c.name,
  'emoji': c.emoji,
  'cover_path': c.coverPath,
  'position': c.position,
  'created_at': _iso(c.createdAt),
  'updated_at': _iso(c.updatedAt),
};

/// A damaged cookbook entry throws (the file is refused); a bad emoji or cover is dropped.
CookbookRow _cookbookFromJson(Map<String, dynamic> j) {
  final id = j['id'], name = j['name'];
  if (id is! String || id.isEmpty || name is! String || name.trim().isEmpty) {
    throw const FormatException('cookbook');
  }
  final emoji = j['emoji'], cover = j['cover_path'];
  return CookbookRow(
    id: id,
    name: name.trim().length > 80 ? name.trim().substring(0, 80) : name.trim(),
    emoji: emoji is String && _okEmoji(emoji) ? emoji : null,
    coverPath: cover is String && isSafeImageName(cover) ? cover : null,
    position: j['position'] is int ? j['position'] as int : 0,
    createdAt: _date(j['created_at']),
    updatedAt: _date(j['updated_at']),
  );
}

String? _iso(DateTime? d) => d?.toUtc().toIso8601String();

DateTime _date(Object? v) {
  final d = v is String ? DateTime.tryParse(v) : null;
  if (d == null) throw const FormatException('bad date');
  return d.toUtc();
}

DateTime? _dateOrNull(Object? v) => v == null ? null : _date(v);

Map<String, Object?> recipeToBackupJson(Recipe r) => {
  ...r.toJson(),
  'extraction_method': r.extractionMethod,
  'edited_at': _iso(r.editedAt),
  'image_path': r.imagePath,
  'diet_mark': r.dietMark,
  'intro': r.intro?.toJson(),
  'favourite': r.favourite,
};

Recipe recipeFromBackupJson(Map<String, dynamic> j) {
  if (j['id'] is! String || (j['id'] as String).isEmpty) throw const FormatException('recipe without id');
  if (j['created_at'] is! String || j['updated_at'] is! String) throw const FormatException('recipe dates');
  final image = j['image_path'] as String?;
  return Recipe.fromJson(j, extractionMethod: j['extraction_method'] as String?).copyWith(
    editedAt: _dateOrNull(j['edited_at']),
    imagePath: image != null && isSafeImageName(image) ? image : null,
    // An unknown mark or a damaged intro is dropped, never the recipe.
    dietMark: DietMark.fromKey(j['diet_mark'] as String?)?.key,
    intro: RecipeIntro.tryFromJson(j['intro']),
    favourite: j['favourite'] == true,
  );
}

Map<String, Object?> _planToJson(PlanEntryRow e) => {
  'id': e.id,
  'day': e.day,
  'slot': e.slot,
  'position': e.position,
  'recipe_id': e.recipeId,
  'note': e.note,
  'servings': e.servings,
  'created_at': _iso(e.createdAt),
};

PlanEntryRow _planFromJson(Map<String, dynamic> j) => PlanEntryRow(
  id: j['id'] as String,
  day: j['day'] as String,
  slot: j['slot'] as String,
  position: j['position'] as int,
  recipeId: j['recipe_id'] as String?,
  note: j['note'] as String?,
  servings: (j['servings'] as num?)?.toDouble(),
  createdAt: _date(j['created_at']),
);

Map<String, Object?> _groceryToJson(GroceryRow g) => {
  'id': g.id,
  'name': g.name,
  'key': g.key,
  'aisle': g.aisle,
  'amount': g.amount,
  'checked': g.checked,
  'manual': g.manual,
  'sources': jsonDecode(g.sources),
  'position': g.position,
  'created_at': _iso(g.createdAt),
};

GroceryRow _groceryFromJson(Map<String, dynamic> j) => GroceryRow(
  id: j['id'] as String,
  name: j['name'] as String,
  key: j['key'] as String,
  aisle: j['aisle'] as String,
  amount: j['amount'] as String?,
  checked: j['checked'] as bool,
  manual: j['manual'] as bool,
  sources: jsonEncode(j['sources'] as List? ?? const []),
  position: j['position'] as int,
  createdAt: _date(j['created_at']),
);

// ---------------------------------------------------------------------------------------------
// Writing

/// Writes [content] to [out] (via a temp file, so a failed write never leaves half a backup).
/// Photos are read from [imageDir]; ones missing on disk are left out.
Future<BackupCounts> writeBackup(
  File out,
  BackupContent content, {
  required Directory imageDir,
  required String appVersion,
  required int schemaVersion,
  BackupKind kind = BackupKind.full,
  DateTime? now,
}) async {
  final photos = {
    for (final name in content.photos)
      if (isSafeImageName(name) && File('${imageDir.path}/$name').existsSync()) name,
  };
  final kept = BackupContent(
    recipes: content.recipes,
    translations: content.translations,
    planEntries: content.planEntries,
    groceryItems: content.groceryItems,
    aisleOverrides: content.aisleOverrides,
    emojiOverrides: content.emojiOverrides,
    nutritionMatches: content.nutritionMatches,
    cookbooks: content.cookbooks,
    cookbookRecipes: content.cookbookRecipes,
    settings: content.settings,
    photos: photos,
  );
  final counts = kept.counts;
  final manifest = {
    'format': backupFormat,
    'format_version': backupFormatVersion,
    'kind': kind.name,
    'app_version': appVersion,
    'schema_version': schemaVersion,
    'created_at': _iso(now ?? DateTime.now()),
    'counts': counts.toJson(),
  };
  final tmp = File('${out.path}.part');
  await out.parent.create(recursive: true);
  final zip = ZipFileEncoder()..create(tmp.path);
  try {
    void addJson(String name, Object? value) =>
        zip.addArchiveFile(ArchiveFile.bytes(name, utf8.encode(const JsonEncoder.withIndent(' ').convert(value))));
    addJson('manifest.json', manifest);
    kept.toFiles().forEach(addJson);
    for (final name in photos) {
      // Photos are already compressed (JPEG/PNG/WebP): store them as they are.
      await zip.addFile(File('${imageDir.path}/$name'), 'images/$name', ZipFileEncoder.store);
    }
    await zip.close();
    await tmp.rename(out.path);
  } catch (_) {
    try {
      await zip.close();
    } catch (_) {}
    if (await tmp.exists()) await tmp.delete();
    rethrow;
  }
  return counts;
}

// ---------------------------------------------------------------------------------------------
// Reading

class BackupManifest {
  const BackupManifest({
    required this.formatVersion,
    required this.appVersion,
    required this.schemaVersion,
    required this.createdAt,
    this.kind = BackupKind.full,
  });
  final int formatVersion;
  final String appVersion;
  final int schemaVersion;
  final DateTime createdAt;
  final BackupKind kind;
}

/// A validated backup, ready to preview and restore. Close it when done.
class OpenedBackup {
  OpenedBackup._(this.manifest, this.content, this._archive, this._input);

  final BackupManifest manifest;
  final BackupContent content;
  final Archive _archive;
  final InputFileStream _input;

  BackupCounts get counts => content.counts;

  bool get isCookbook => manifest.kind == BackupKind.cookbook;

  /// A cookbook file's cookbook (it holds exactly one).
  CookbookRow? get cookbook => isCookbook ? content.cookbooks.single : null;

  /// A photo's bytes, or null when it's missing or too large.
  Uint8List? photo(String name) {
    if (!content.photos.contains(name)) return null;
    final f = _archive.findFile('images/$name');
    if (f == null || !f.isFile || f.size > _maxImageBytes) return null;
    final bytes = f.readBytes();
    return bytes == null || bytes.length > _maxImageBytes ? null : bytes;
  }

  Future<void> close() => _input.close();
}

/// Upgrades the JSON files of a backup written at [fromSchema] to the current shape. Each step
/// only adds what that schema version added, so data is never dropped.
Map<String, Object?> migrateBackupFiles(
  Map<String, Object?> files,
  int fromSchema, {
  int fromFormat = backupFormatVersion,
}) {
  final out = Map<String, Object?>.of(files);
  // Format 3 -> 4: "ai_generated" recipes and the Preferences settings (pref_diet, pref_avoid).
  // Nothing to add: absent settings mean the defaults. Older formats never held AI-created
  // recipes, so a recipe there that claims to be one is treated as manual (it has no source).
  if (fromFormat < 4 && out['recipes.json'] is List) {
    out['recipes.json'] = [
      for (final r in out['recipes.json']! as List)
        if (r is Map<String, dynamic> && r['extraction_method'] == 'ai_generated')
          <String, dynamic>{...r, 'extraction_method': null}
        else
          r,
    ];
  }
  // v1 -> v2: recipes gained edited_at and image_path (absent means null).
  // v2 -> v3: translations.
  if (fromSchema < 3) out['translations.json'] = const [];
  // v3 -> v4: meal plan, grocery list, aisle choices.
  if (fromSchema < 4) {
    out['meal_plan.json'] = const [];
    out['grocery.json'] = const [];
    out['aisle_overrides.json'] = const [];
  }
  // v4 -> v5: recipes gained diet_mark and intro (absent means null); emoji choices.
  if (fromSchema < 5) out['emoji_overrides.json'] = const [];
  // v5 -> v6: nutrition matches (user choices and cached AI picks).
  if (fromSchema < 6) out['nutrition_matches.json'] = const [];
  // v6 -> v7: cookbooks and their recipes; recipes gained favourite (absent means false).
  if (fromSchema < 7) {
    out['cookbooks.json'] = const [];
    out['cookbook_recipes.json'] = const [];
  }
  for (final name in _dataFiles) {
    out[name] ??= name == 'settings.json' ? const <String, Object?>{} : const [];
  }
  return out;
}

const _dataFiles = [
  'recipes.json',
  'translations.json',
  'meal_plan.json',
  'grocery.json',
  'aisle_overrides.json',
  'emoji_overrides.json',
  'nutrition_matches.json',
  'cookbooks.json',
  'cookbook_recipes.json',
  'settings.json',
];

/// Opens and fully validates [file] without writing anything. Throws [BackupException] for a
/// foreign, damaged or too-new file.
Future<OpenedBackup> openBackup(File file, {required int currentSchema}) async {
  final InputFileStream input;
  try {
    final head = await file.openRead(0, 4).fold<List<int>>([], (a, b) => a..addAll(b));
    if (head.length < 4 || head[0] != 0x50 || head[1] != 0x4b) throw const BackupException(damagedMessage);
    input = InputFileStream(file.path);
  } on BackupException {
    rethrow;
  } catch (_) {
    throw const BackupException(damagedMessage);
  }
  try {
    final archive = ZipDecoder().decodeStream(input);
    final opened = _validate(archive, currentSchema);
    return OpenedBackup._(opened.$1, opened.$2, archive, input);
  } catch (e) {
    await input.close();
    if (e is BackupException) rethrow;
    throw const BackupException(damagedMessage);
  }
}

(BackupManifest, BackupContent) _validate(Archive archive, int currentSchema) {
  if (archive.length > _maxEntries) throw const BackupException(damagedMessage);
  var total = 0;
  for (final f in archive) {
    total += f.size;
    if (total > _maxTotalBytes) throw const BackupException('This backup is too large to restore.');
  }

  Object? readJson(String name) {
    final f = archive.findFile(name);
    if (f == null) return null;
    if (!f.isFile || f.size > _maxJsonBytes) throw const BackupException(damagedMessage);
    final bytes = f.readBytes();
    if (bytes == null || bytes.length > _maxJsonBytes) throw const BackupException(damagedMessage);
    return jsonDecode(utf8.decode(bytes));
  }

  final m = readJson('manifest.json');
  if (m is! Map<String, dynamic> || m['format'] != backupFormat) throw const BackupException(damagedMessage);
  final formatVersion = m['format_version'];
  final schema = m['schema_version'];
  if (formatVersion is! int || schema is! int || formatVersion < 1 || schema < 1) {
    throw const BackupException(damagedMessage);
  }
  if (formatVersion > backupFormatVersion || schema > currentSchema) {
    throw const BackupException(
      'This backup was made by a newer version of SousBro. Update the app, then restore it again.',
    );
  }
  final kind = switch (m['kind']) {
    null || 'full' => BackupKind.full,
    'cookbook' when formatVersion >= 5 => BackupKind.cookbook,
    _ => throw const BackupException(damagedMessage),
  };
  final manifest = BackupManifest(
    formatVersion: formatVersion,
    appVersion: m['app_version'] as String? ?? '?',
    schemaVersion: schema,
    createdAt: _date(m['created_at']),
    kind: kind,
  );
  if (archive.findFile('recipes.json') == null) throw const BackupException(damagedMessage);

  final files = migrateBackupFiles({for (final n in _dataFiles) n: readJson(n)}, schema, fromFormat: formatVersion);
  List<Map<String, dynamic>> list(String name) => [for (final e in files[name]! as List) e as Map<String, dynamic>];

  final recipes = [for (final j in list('recipes.json')) recipeFromBackupJson(j)];
  final ids = {for (final r in recipes) r.id};
  if (ids.length != recipes.length) throw const BackupException(damagedMessage);
  final cookbooks = [for (final j in list('cookbooks.json')) _cookbookFromJson(j)];
  final bookIds = {for (final c in cookbooks) c.id};
  if (bookIds.length != cookbooks.length) throw const BackupException(damagedMessage);
  if (kind == BackupKind.cookbook && cookbooks.length != 1) throw const BackupException(damagedMessage);
  final photosInZip = {
    for (final f in archive)
      if (f.isFile && f.name.startsWith('images/') && isSafeImageName(f.name.substring(7))) f.name.substring(7),
  };
  final content = BackupContent(
    recipes: recipes,
    translations: [
      for (final j in list('translations.json'))
        if (ids.contains(j['recipe_id']))
          BackupTranslation(
            j['recipe_id'] as String,
            RecipeTranslation.fromJson(j['translation'] as Map<String, dynamic>),
          ),
    ],
    planEntries: [
      for (final j in list('meal_plan.json'))
        // An entry of a recipe that isn't in the backup can't be restored (it would point nowhere).
        if (j['recipe_id'] == null || ids.contains(j['recipe_id'])) _planFromJson(j),
    ],
    groceryItems: [for (final j in list('grocery.json')) _groceryFromJson(j)],
    aisleOverrides: [
      for (final j in list('aisle_overrides.json'))
        AisleOverrideRow(key: j['key'] as String, aisle: j['aisle'] as String),
    ],
    emojiOverrides: [
      for (final j in list('emoji_overrides.json'))
        if (j['key'] is String && j['emoji'] is String && _okEmoji(j['emoji'] as String))
          EmojiOverrideRow(key: j['key'] as String, emoji: j['emoji'] as String),
    ],
    nutritionMatches: [
      for (final j in list('nutrition_matches.json'))
        if (j['key'] is String &&
            (j['food_id'] == null || j['food_id'] is String) &&
            (j['source'] == 'user' || j['source'] == 'ai'))
          NutritionMatchRow(
            key: j['key'] as String,
            foodId: j['food_id'] as String?,
            source: j['source'] as String,
            updatedAt: _date(j['updated_at']),
          ),
    ],
    cookbooks: cookbooks,
    cookbookRecipes: [
      for (final j in list('cookbook_recipes.json'))
        // Only links between a cookbook and a recipe that are both in the file.
        if (bookIds.contains(j['cookbook_id']) && ids.contains(j['recipe_id']))
          CookbookRecipeRow(
            cookbookId: j['cookbook_id'] as String,
            recipeId: j['recipe_id'] as String,
            addedAt: _date(j['added_at']),
          ),
    ],
    // A cookbook file never carries settings.
    settings: kind == BackupKind.cookbook ? const {} : cleanSettings(files['settings.json']! as Map<String, dynamic>),
    photos: {
      for (final r in recipes)
        if (r.imagePath case final p? when photosInZip.contains(p)) p,
      for (final c in cookbooks)
        if (c.coverPath case final p? when photosInZip.contains(p)) p,
    },
  );
  return (manifest, kind == BackupKind.cookbook ? _cookbookOnly(content) : content);
}

/// What a cookbook file may bring in: its cookbook, the live recipes in it (no hearts: those are
/// the sender's) and their photos. Anything else in the file is ignored.
BackupContent _cookbookOnly(BackupContent c) {
  final members = {for (final m in c.cookbookRecipes) m.recipeId};
  final recipes = [
    for (final r in c.recipes)
      if (members.contains(r.id) && r.deletedAt == null) r.copyWith(favourite: false),
  ];
  final ids = {for (final r in recipes) r.id};
  final cover = c.cookbooks.single.coverPath;
  return BackupContent(
    recipes: recipes,
    translations: const [],
    planEntries: const [],
    groceryItems: const [],
    aisleOverrides: const [],
    emojiOverrides: const [],
    cookbooks: c.cookbooks,
    cookbookRecipes: [
      for (final m in c.cookbookRecipes)
        if (ids.contains(m.recipeId)) m,
    ],
    settings: const {},
    photos: {
      for (final r in recipes)
        if (r.imagePath case final p? when c.photos.contains(p)) p,
      if (cover != null && c.photos.contains(cover)) cover,
    },
  );
}

/// A picked emoji is short text (one emoji, maybe with modifiers), never a long string.
bool _okEmoji(String e) => e.isNotEmpty && e.runes.length <= 16;
