/// Offline suggestions from the user's saved recipes: hard excludes (deleted, diet, avoid list),
/// then a score on time, meal, cuisine, taste, mood and what's on hand, with a one-line "why".
/// No network, no AI.
library;

import 'dart:math';

import '../data/recipe.dart';
import '../grocery/grocery_names.dart';
import 'ask_query.dart';
import 'ingredient_rules.dart';

class Suggestion {
  const Suggestion(this.recipe, this.score, this.why);
  final Recipe recipe;
  final double score;

  /// One short line: "Veg · 25 min · uses your paneer".
  final String why;
}

/// Total time: total, else prep + cook, else null (unknown).
int? recipeMinutes(Recipe r) {
  if (r.totalMin != null && r.totalMin! > 0) return r.totalMin;
  final sum = (r.prepMin ?? 0) + (r.cookMin ?? 0);
  return sum > 0 ? sum : null;
}

const _mealWords = {
  Meal.breakfast: ['breakfast', 'brunch', 'nashta', 'naashta', 'nasta', 'morning'],
  Meal.lunch: ['lunch', 'main', 'main course', 'main dish', 'thali', 'curry', 'sabzi', 'bhaji', 'dal', 'rice'],
  Meal.dinner: ['dinner', 'supper', 'main', 'main course', 'main dish', 'curry', 'sabzi', 'bhaji', 'dal'],
  Meal.snack: ['snack', 'starter', 'appetizer', 'appetiser', 'chaat', 'tea time', 'teatime', 'side', 'finger food'],
};

const _tasteWords = {
  Taste.spicy: [
    'spicy',
    'hot',
    'chilli',
    'chili',
    'mirchi',
    'mirch',
    'teekha',
    'tikhat',
    'schezwan',
    'szechuan',
    'peri peri',
    'vindaloo',
    'kolhapuri',
    'chettinad',
    'pepper',
    'jalapeno',
    'sriracha',
    'gochujang',
    'masala',
  ],
  Taste.tangy: [
    'tangy',
    'sour',
    'tamarind',
    'imli',
    'chinch',
    'lemon',
    'lime',
    'kokum',
    'amchur',
    'raw mango',
    'kairi',
    'chaat',
    'vinegar',
    'rasam',
    'pickle',
    'achari',
    'yogurt',
  ],
  Taste.sweet: [
    'sweet',
    'dessert',
    'kheer',
    'halwa',
    'ladoo',
    'laddu',
    'barfi',
    'cake',
    'cookie',
    'brownie',
    'pudding',
    'jaggery',
    'gud',
    'gul',
    'payasam',
    'sheera',
    'modak',
    'puran',
    'jam',
    'honey',
    'chocolate',
    'pancake',
  ],
  Taste.mild: ['mild', 'creamy', 'plain', 'simple', 'comforting', 'khichdi', 'curd rice', 'stew', 'soup', 'korma'],
};

const _moodWords = {
  Mood.comfort: [
    'comfort',
    'khichdi',
    'dal',
    'curry',
    'soup',
    'stew',
    'pasta',
    'mac',
    'cheese',
    'biryani',
    'rajma',
    'chole',
    'paratha',
    'butter',
    'creamy',
    'pav bhaji',
    'maggi',
    'noodle',
    'pulao',
    'kadhi',
    'varan',
    'bhaat',
    'gravy',
  ],
  Mood.light: [
    'salad',
    'soup',
    'steamed',
    'grilled',
    'sprout',
    'poha',
    'upma',
    'idli',
    'oats',
    'millet',
    'light',
    'fresh',
    'raita',
    'stir fry',
    'stir-fry',
    'koshimbir',
    'chilla',
    'dhokla',
    'moong',
    'clear',
    'bowl',
  ],
  Mood.celebration: [
    'biryani',
    'paneer',
    'cake',
    'kheer',
    'festive',
    'festival',
    'party',
    'korma',
    'pulao',
    'special',
    'tikka',
    'tandoori',
    'shahi',
    'makhani',
    'malai',
    'gulab jamun',
    'puran poli',
    'modak',
    'roast',
    'dessert',
  ],
  Mood.lazy: ['quick', 'easy', 'one pot', 'one-pot', 'instant', 'simple', 'minute', 'lazy', 'no cook', 'leftover'],
  Mood.adventurous: [
    'fusion',
    'korean',
    'thai',
    'mexican',
    'japanese',
    'vietnamese',
    'lebanese',
    'ethiopian',
    'peruvian',
    'moroccan',
    'greek',
    'turkish',
    'burmese',
    'malaysian',
    'indonesian',
    'sushi',
    'ramen',
    'kimchi',
    'taco',
  ],
};

final _wordSplit = RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true);

/// Lowercase words of [text] with single spaces, padded so ' word ' matches whole words.
String _padded(String text) => ' ${text.toLowerCase().split(_wordSplit).where((w) => w.isNotEmpty).join(' ')} ';

bool _hasWord(String padded, String word) => padded.contains(' ${word.toLowerCase()} ');

List<String> _hits(String padded, List<String> words) => [
  for (final w in words)
    if (_hasWord(padded, w) || (w.length > 3 && _hasWord(padded, '${w}s'))) w,
];

/// Ranks [recipes] for [q]. Pantry [staples] count as on hand. Deleted recipes, diet breaks and
/// avoid-list hits are never returned. Best first; ties keep the newer recipe first.
List<Suggestion> rankSaved(AskQuery q, List<Recipe> recipes, {List<String> staples = const []}) {
  final cuisineCounts = <String, int>{};
  for (final r in recipes) {
    final c = r.cuisine?.trim().toLowerCase();
    if (c != null && c.isNotEmpty) cuisineCounts[c] = (cuisineCounts[c] ?? 0) + 1;
  }
  final out = <Suggestion>[];
  for (final r in recipes) {
    if (r.deletedAt != null) continue;
    if (recipeDietViolation(r, q.diet) != null) continue;
    if (recipeAvoidHit(r, q.avoid) != null) continue;
    final s = _score(q, r, staples, cuisineCounts);
    out.add(s);
  }
  out.sort((a, b) {
    final c = b.score.compareTo(a.score);
    return c != 0 ? c : b.recipe.updatedAt.compareTo(a.recipe.updatedAt);
  });
  return out;
}

Suggestion _score(AskQuery q, Recipe r, List<String> staples, Map<String, int> cuisineCounts) {
  var score = 0.0;
  final why = <String>[]; // diet, time, what's used first; the rest after
  final extra = <String>[];
  final about = _padded([r.title, r.description ?? '', ...r.tags, r.cuisine ?? '', r.mealType ?? ''].join(' '));
  final items = [for (final g in r.ingredientGroups) ...g.items];
  final ingredientsText = _padded(items.map((i) => i.item).join(' '));

  if (q.diet != null && q.diet != AskDiet.nonVeg) why.add(q.diet!.label);

  final minutes = recipeMinutes(r);
  final max = q.time?.maxMin;
  if (max != null) {
    if (minutes == null) {
      score -= 0.5;
    } else if (minutes <= max) {
      score += 3;
      why.add('$minutes min');
    } else if (minutes <= max * 1.5) {
      score += 0.5;
      why.add('$minutes min');
    } else {
      score -= 3;
    }
  } else if (q.time == TimeLimit.relaxed && minutes != null && minutes >= 45) {
    score += 1;
    why.add('a slow $minutes-min cook');
  }

  if (q.meal case final meal?) {
    final mt = r.mealType?.toLowerCase() ?? '';
    if (mt.contains(meal.name) || r.tags.any((t) => t.toLowerCase() == meal.name)) {
      score += 2.5;
      extra.add('great for ${meal.label.toLowerCase()}');
    } else if (_hits(about, _mealWords[meal]!).isNotEmpty) {
      score += 1;
    }
  }

  if (q.cuisine case final c? when c.trim().isNotEmpty) {
    final want = c.trim().toLowerCase();
    if ((r.cuisine?.toLowerCase().contains(want) ?? false) || _hasWord(about, want)) {
      score += 3;
      extra.add(r.cuisine ?? c.trim());
    }
  }

  if (q.taste case final t?) {
    final hits = _hits(about, _tasteWords[t]!).length + 0.5 * _hits(ingredientsText, _tasteWords[t]!).length;
    if (hits > 0) {
      score += min(3.0, 1.5 * hits);
      extra.add(t.label.toLowerCase());
    }
    if (t == Taste.mild && _hits(about, _tasteWords[Taste.spicy]!.where((w) => w != 'masala').toList()).isNotEmpty) {
      score -= 2;
    }
  }

  if (q.mood case final m?) {
    var hits = _hits(about, _moodWords[m]!).length.toDouble();
    if (m == Mood.lazy) {
      if (minutes != null && minutes <= 20) hits += 1.5;
      if (r.steps.isNotEmpty && r.steps.length <= 5) hits += 1;
    }
    if (m == Mood.adventurous) {
      final c = r.cuisine?.trim().toLowerCase();
      if (c != null && c.isNotEmpty && (cuisineCounts[c] ?? 0) <= 1 && cuisineCounts.length > 1) hits += 1.5;
    }
    if (hits > 0) {
      score += min(3.0, 1.2 * hits);
      extra.add(switch (m) {
        Mood.comfort => 'proper comfort food',
        Mood.light => 'nice and light',
        Mood.celebration => 'party-worthy',
        Mood.lazy => 'low effort',
        Mood.adventurous => 'something different',
      });
    }
  }

  if (q.onHand.isNotEmpty && items.isNotEmpty) {
    final used = <String>[];
    for (final have in q.onHand) {
      if (items.any((i) => usesHave(i.item, have))) used.add(displayName(have).toLowerCase());
    }
    if (used.isNotEmpty) {
      final needed = items.where((i) => !isPantryStaple(i.item, staples)).length;
      score += 2.0 * used.length + (needed == 0 ? 0 : 2.0 * used.length / needed);
      why.add('uses your ${used.take(3).join(', ')}');
    }
  }

  if (q.note case final note? when note.trim().isNotEmpty) {
    for (final w in note.toLowerCase().split(_wordSplit).where((w) => w.length > 2)) {
      if (_hasWord(about, w) || _hasWord(ingredientsText, w)) score += 1;
    }
  }

  return Suggestion(r, score, _whyLine([...why, ...extra]));
}

String _whyLine(List<String> parts) {
  if (parts.isEmpty) return 'One of yours, and it fits';
  final line = parts.take(4).join(' · ');
  return line[0].toUpperCase() + line.substring(1);
}

// -- What can I cook? -------------------------------------------------------------------

class CoverageMatch {
  const CoverageMatch(this.recipe, {required this.have, required this.total, required this.missing});
  final Recipe recipe;
  final int have;
  final int total;

  /// Display names of what's missing, in recipe order, no duplicates.
  final List<String> missing;

  double get coverage => total == 0 ? 0 : have / total;

  /// "You have 8 of 10".
  String get label => 'You have $have of $total';
}

/// Lines that don't count as needing to be bought ("salt to taste", "oil for frying").
final _optional = RegExp(
  r'\b(to taste|for (frying|garnish|garnishing|greasing|serving)|optional|as needed)\b',
  caseSensitive: false,
);

/// Saved recipes ranked by how much of them [haves] (plus pantry [staples]) covers. Only recipes
/// that use at least one of [haves] are listed. [diet] and [avoid] are hard excludes.
List<CoverageMatch> rankByCoverage(
  List<Recipe> recipes,
  List<String> haves, {
  List<String> staples = const [],
  AskDiet? diet,
  List<String> avoid = const [],
}) {
  if (haves.isEmpty) return const [];
  final out = <CoverageMatch>[];
  for (final r in recipes) {
    if (r.deletedAt != null) continue;
    if (recipeDietViolation(r, diet) != null || recipeAvoidHit(r, avoid) != null) continue;
    final seen = <String>{};
    var have = 0;
    var usesAny = false;
    final missing = <String>[];
    for (final i in [for (final g in r.ingredientGroups) ...g.items]) {
      final key = normalizeName(i.item);
      if (key.isEmpty || !seen.add(key)) continue;
      if (_optional.hasMatch(i.raw) || _optional.hasMatch(i.note ?? '')) {
        seen.remove(key);
        continue;
      }
      if (haves.any((h) => usesHave(i.item, h))) {
        have++;
        usesAny = true;
      } else if (isPantryStaple(i.item, staples)) {
        have++;
      } else {
        missing.add(displayName(i.item));
      }
    }
    if (!usesAny) continue;
    out.add(CoverageMatch(r, have: have, total: have + missing.length, missing: missing));
  }
  out.sort((a, b) {
    final c = b.coverage.compareTo(a.coverage);
    if (c != 0) return c;
    final m = a.missing.length.compareTo(b.missing.length);
    return m != 0 ? m : a.recipe.title.toLowerCase().compareTo(b.recipe.title.toLowerCase());
  });
  return out;
}
