import 'dart:convert';

import 'recipe.dart';

/// A language a recipe can be translated into.
class TranslationLanguage {
  const TranslationLanguage(this.code, this.name, this.native);

  /// BCP 47 code ("hi").
  final String code;

  /// English name, used in the prompt ("Hindi").
  final String name;

  /// The name in the language itself ("हिन्दी"), shown next to [name].
  final String native;

  String get label => name == native ? name : '$name ($native)';
}

const translationLanguages = [
  TranslationLanguage('en', 'English', 'English'),
  TranslationLanguage('hi', 'Hindi', 'हिन्दी'),
  TranslationLanguage('mr', 'Marathi', 'मराठी'),
  TranslationLanguage('gu', 'Gujarati', 'ગુજરાતી'),
  TranslationLanguage('bn', 'Bengali', 'বাংলা'),
  TranslationLanguage('ta', 'Tamil', 'தமிழ்'),
  TranslationLanguage('te', 'Telugu', 'తెలుగు'),
  TranslationLanguage('kn', 'Kannada', 'ಕನ್ನಡ'),
  TranslationLanguage('es', 'Spanish', 'Español'),
  TranslationLanguage('fr', 'French', 'Français'),
  TranslationLanguage('de', 'German', 'Deutsch'),
  TranslationLanguage('it', 'Italian', 'Italiano'),
];

TranslationLanguage? languageFor(String? code) {
  if (code == null) return null;
  final base = code.toLowerCase().split(RegExp('[-_]')).first;
  for (final l in translationLanguages) {
    if (l.code == base) return l;
  }
  return null;
}

/// One recipe's text in another language, stored next to the original (which is never changed).
/// Only text is translated: quantities, units, timers, times and servings always come from the
/// original. Not part of the Recipe JSON (exports leave translations out).
class RecipeTranslation {
  const RecipeTranslation({
    required this.lang,
    required this.title,
    this.description,
    this.notes,
    required this.groupNames,
    required this.ingredients,
    required this.steps,
    required this.sourceHash,
    required this.promptVersion,
    required this.createdAt,
  });

  final String lang;
  final String title;
  final String? description;
  final String? notes;

  /// One per ingredient group of the original, in order.
  final List<String?> groupNames;

  /// One list per group, one ingredient per original ingredient, quantities and units unchanged.
  final List<List<Ingredient>> ingredients;
  final List<String> steps;

  /// [translationSourceHash] of the original when this was made: a later edit makes it stale.
  final String sourceHash;
  final String promptVersion;
  final DateTime createdAt;

  /// The original was edited after this translation was made.
  bool isStaleFor(Recipe original) => sourceHash != translationSourceHash(original);

  /// [original] with the translated text. Anything the translation doesn't cover (an edit added
  /// a step, say) keeps the original's text.
  Recipe applyTo(Recipe original) => original.copyWith(
    title: title,
    description: original.description == null ? null : (description ?? original.description),
    notes: original.notes == null ? null : (notes ?? original.notes),
    language: lang,
    ingredientGroups: [
      for (final (gi, g) in original.ingredientGroups.indexed)
        IngredientGroup(
          name: g.name == null ? null : (gi < groupNames.length ? groupNames[gi] ?? g.name : g.name),
          items: [
            for (final (ii, i) in g.items.indexed)
              gi < ingredients.length && ii < ingredients[gi].length ? ingredients[gi][ii] : i,
          ],
        ),
    ],
    steps: [
      for (final (si, s) in original.steps.indexed)
        RecipeStep(text: si < steps.length ? steps[si] : s.text, timerSec: s.timerSec),
    ],
  );

  /// For search: the translated title and ingredient names.
  String get searchIngredients => [for (final g in ingredients) ...g.map((i) => i.item)].join('\n');

  Map<String, Object?> toJson() => {
    'lang': lang,
    'title': title,
    'description': description,
    'notes': notes,
    'groups': groupNames,
    'ingredients': [
      for (final g in ingredients) [for (final i in g) i.toJson()],
    ],
    'steps': steps,
    'source_hash': sourceHash,
    'prompt_version': promptVersion,
    'created_at': createdAt.toUtc().toIso8601String(),
  };

  factory RecipeTranslation.fromJson(Map<String, dynamic> j) => RecipeTranslation(
    lang: j['lang'] as String,
    title: j['title'] as String,
    description: j['description'] as String?,
    notes: j['notes'] as String?,
    groupNames: (j['groups'] as List).cast<String?>(),
    ingredients: [
      for (final g in j['ingredients'] as List)
        [for (final i in g as List) Ingredient.fromJson(i as Map<String, dynamic>)],
    ],
    steps: (j['steps'] as List).cast<String>(),
    sourceHash: j['source_hash'] as String,
    promptVersion: j['prompt_version'] as String,
    createdAt: DateTime.parse(j['created_at'] as String),
  );
}

/// A fingerprint of the text a translation is made from (64-bit FNV-1a of its JSON).
String translationSourceHash(Recipe r) {
  final text = jsonEncode([
    r.title,
    r.description,
    r.notes,
    for (final g in r.ingredientGroups) [g.name, for (final i in g.items) i.toJson()],
    for (final s in r.steps) s.text,
  ]);
  var h = 0xcbf29ce484222325;
  for (final b in utf8.encode(text)) {
    h ^= b;
    h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return h.toUnsigned(64).toRadixString(16).padLeft(16, '0');
}
