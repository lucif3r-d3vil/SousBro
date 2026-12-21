/// Discover's taste profile: what the user saves, counted on the phone. Nothing here is stored or
/// sent anywhere; only the search terms built from it (discover_queries.dart) leave the phone.
library;

import '../askbro/ask_query.dart';
import '../data/diet_mark.dart';
import '../data/recipe.dart';
import '../grocery/grocery_names.dart';

/// Ingredients a recipe video can be searched by. Pantry basics (salt, oil, onion…) never make a
/// good search, so only these count. Normalized with [normalizeName] when matched.
const heroIngredients = [
  'paneer',
  'chicken',
  'mutton',
  'fish',
  'prawn',
  'egg',
  'potato',
  'mushroom',
  'chickpea',
  'chana',
  'rajma',
  'dal',
  'lentil',
  'moong',
  'spinach',
  'palak',
  'methi',
  'cauliflower',
  'okra',
  'bhindi',
  'eggplant',
  'brinjal',
  'cabbage',
  'tofu',
  'soya chunk',
  'pasta',
  'noodle',
  'oats',
  'poha',
  'rava',
  'semolina',
  'besan',
  'corn',
  'peas',
  'sweet potato',
  'broccoli',
  'cheese',
  'chocolate',
  'banana',
  'mango',
  'coconut',
  'quinoa',
  'millet',
  'ragi',
  'jowar',
  'bajra',
  'sabudana',
  'bottle gourd',
  'lauki',
  'pumpkin',
  'beetroot',
  'carrot',
  'capsicum',
  'avocado',
  'strawberry',
  'apple',
  'almond',
];

/// Languages Discover can search in (Settings > Preferences > Discover languages).
const discoverLanguages = {'en': 'English', 'hi': 'Hindi', 'mr': 'Marathi'};

class TasteProfile {
  const TasteProfile({
    required this.recipeCount,
    required this.cuisines,
    required this.ingredients,
    required this.mealTypes,
    required this.vegShare,
    required this.quickShare,
    required this.languages,
    this.diet,
    this.avoid = const [],
  });

  final int recipeCount;

  /// Most saved first, with the number of recipes: ("maharashtrian", 6).
  final List<(String, int)> cuisines;
  final List<(String, int)> ingredients;
  final List<(String, int)> mealTypes;

  /// Share of recipes that are vegetarian (the user's mark, else inferred), or null with none.
  final double? vegShare;

  /// Share of recipes with a known time that take 30 minutes or less, or null with none.
  final double? quickShare;

  /// Recipes per language ("en", "hi", "mr"…).
  final Map<String, int> languages;

  /// Ask Bro's default diet and avoid list (Settings > Preferences).
  final AskDiet? diet;
  final List<String> avoid;

  bool get prefersQuick => (quickShare ?? 0) >= 0.5;

  /// Mostly vegetarian saves (at least 5 recipes, 90% veg), or a veg-type diet set.
  bool get leansVeg => switch (diet) {
    AskDiet.veg || AskDiet.vegan || AskDiet.jain || AskDiet.eggetarian => true,
    AskDiet.nonVeg => false,
    null => recipeCount >= 5 && (vegShare ?? 0) >= 0.9,
  };

  static TasteProfile build(Iterable<Recipe> recipes, {AskDiet? diet, List<String> avoid = const []}) {
    final cuisines = <String, int>{};
    final ingredients = <String, int>{};
    final meals = <String, int>{};
    final languages = <String, int>{};
    var count = 0, veg = 0, marked = 0, timed = 0, quick = 0;
    final heroes = [for (final h in heroIngredients) (h, normalizeName(h))];
    for (final r in recipes) {
      if (r.deletedAt != null) continue;
      count++;
      final cuisine = _clean(r.cuisine);
      if (cuisine != null) cuisines[cuisine] = (cuisines[cuisine] ?? 0) + 1;
      final meal = _clean(r.mealType);
      if (meal != null) meals[meal] = (meals[meal] ?? 0) + 1;
      final seen = <String>{};
      for (final i in r.ingredientGroups.expand((g) => g.items)) {
        final name = ' ${normalizeName(i.item)} ';
        for (final (hero, norm) in heroes) {
          if (name.contains(' $norm ') && seen.add(norm)) {
            ingredients[hero] = (ingredients[hero] ?? 0) + 1;
          }
        }
      }
      final mark = dietMarkFor(r);
      if (mark != null) {
        marked++;
        if (mark == DietMark.veg) veg++;
      }
      final minutes = r.totalMin ?? ((r.prepMin ?? 0) + (r.cookMin ?? 0));
      if (minutes > 0) {
        timed++;
        if (minutes <= 30) quick++;
      }
      final lang = recipeLanguage(r);
      languages[lang] = (languages[lang] ?? 0) + 1;
    }
    return TasteProfile(
      recipeCount: count,
      cuisines: _ranked(cuisines),
      ingredients: _ranked(ingredients),
      mealTypes: _ranked(meals),
      vegShare: marked == 0 ? null : veg / marked,
      quickShare: timed == 0 ? null : quick / timed,
      languages: languages,
      diet: diet,
      avoid: avoid,
    );
  }
}

final _devanagari = RegExp('[\u0900-\u097F]');

/// "en", "hi", "mr" or another two-letter code: the recipe's `language`, else Devanagari in the
/// title counts as Hindi, else English.
String recipeLanguage(Recipe r) {
  final raw = r.language?.trim().toLowerCase();
  if (raw != null && raw.isNotEmpty) {
    if (raw.startsWith('hindi')) return 'hi';
    if (raw.startsWith('marathi')) return 'mr';
    if (raw.startsWith('english')) return 'en';
    return raw.split(RegExp('[-_]')).first;
  }
  return _devanagari.hasMatch(r.title) ? 'hi' : 'en';
}

String? _clean(String? s) {
  final t = s?.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  if (t == null || t.isEmpty || t.length > 30) return null;
  return t;
}

List<(String, int)> _ranked(Map<String, int> counts) =>
    (counts.entries.toList()..sort((a, b) {
          final c = b.value.compareTo(a.value);
          return c != 0 ? c : a.key.compareTo(b.key);
        }))
        .map((e) => (e.key, e.value))
        .toList();
