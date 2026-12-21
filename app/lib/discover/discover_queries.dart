/// Discover's searches: 3–5 short queries built from the taste profile, each with the "why" line
/// its cards show. These strings are the only thing about the user that leaves the phone.
library;

import '../askbro/ask_query.dart';
import '../askbro/ingredient_rules.dart';
import 'discover_feedback.dart';
import 'taste_profile.dart';

/// Hard cap on searches per refresh.
const maxDiscoverQueries = 5;

class DiscoverQuery {
  const DiscoverQuery({required this.text, required this.term, required this.why, this.language = 'en'});

  /// What is searched: "quick paneer recipe".
  final String text;

  /// The taste it comes from ("paneer", "maharashtrian"): "Not interested" lowers its weight.
  final String term;

  /// Shown on its cards: "Because you save a lot of paneer".
  final String why;
  final String language;

  Map<String, Object?> toJson() => {'text': text, 'term': term, 'why': why, 'language': language};

  static DiscoverQuery fromJson(Map<String, Object?> j) => DiscoverQuery(
    text: j['text']! as String,
    term: j['term']! as String,
    why: j['why']! as String,
    language: j['language'] as String? ?? 'en',
  );
}

/// The queries for [profile]: up to 2 ingredients, 2 cuisines and a meal type, weighted down by
/// "Not interested", never for a term on the avoid list or against the diet. Hindi/Marathi
/// versions are added for [languages] the user also saves recipes in.
List<DiscoverQuery> buildDiscoverQueries(
  TasteProfile profile, {
  DiscoverFeedback feedback = const DiscoverFeedback(),
  Set<String> languages = const {'en', 'hi', 'mr'},
}) {
  final quick = profile.prefersQuick ? 'quick ' : '';
  final veg = switch (profile.diet) {
    AskDiet.vegan => 'vegan ',
    AskDiet.jain => 'jain ',
    _ when profile.leansVeg => 'veg ',
    _ => '',
  };

  bool allowed(String term) =>
      avoidHit(term, profile.avoid) == null && dietViolation(term, profile.diet) == null && !feedback.isMuted(term);

  final candidates = <(double, String, DiscoverQuery)>[]; // (score, kind, query)
  void add(String kind, String term, int count, String text, String why) {
    if (!allowed(term)) return;
    candidates.add((count * feedback.termWeight(term), kind, DiscoverQuery(text: text, term: term, why: why)));
  }

  for (final (item, n) in profile.ingredients.take(4)) {
    if (n < 2) continue;
    add('ingredient', item, n, '$quick$item recipe', 'Because you save a lot of $item');
  }
  final topMeal = profile.mealTypes.where((m) => m.$2 >= 2).firstOrNull;
  for (final (cuisine, n) in profile.cuisines.take(3)) {
    if (n < 2) continue;
    final label = _title(cuisine);
    final dish = cuisine.contains('veg') ? '' : veg;
    add('cuisine', cuisine, n, '$dish$cuisine recipe', 'Because you save $label recipes');
  }
  if (topMeal != null) {
    final (meal, n) = topMeal;
    final cuisine = profile.cuisines.where((c) => c.$2 >= 2 && allowed(c.$1)).firstOrNull?.$1;
    add(
      'meal',
      meal,
      n,
      [veg.trim(), ?cuisine, meal, 'recipe'].where((s) => s.isNotEmpty).join(' '),
      'Because you save $meal ideas',
    );
  }
  candidates.sort((a, b) => b.$1.compareTo(a.$1));

  const perKind = {'ingredient': 2, 'cuisine': 2, 'meal': 1};
  final used = <String, int>{};
  final picked = <DiscoverQuery>[];
  for (final (_, kind, q) in candidates) {
    if ((used[kind] ?? 0) >= perKind[kind]!) continue;
    if (picked.any((p) => p.term == q.term)) continue;
    used[kind] = (used[kind] ?? 0) + 1;
    picked.add(q);
  }

  // Too few saves to say much: a gentle start, shaped by the diet and speed we know.
  if (picked.length < 3) {
    for (final (text, term) in [
      ('${quick}easy ${veg}dinner recipe', 'dinner'),
      ('${quick}healthy ${veg}breakfast recipe', 'breakfast'),
      ('easy ${veg}snack recipe', 'snack'),
    ]) {
      if (picked.length >= 3) break;
      if (!allowed(term) || picked.any((p) => p.term == term)) continue;
      picked.add(
        DiscoverQuery(
          text: text.replaceAll(RegExp(r'\s+'), ' ').trim(),
          term: term,
          why: 'Popular easy recipes to start with',
        ),
      );
    }
  }

  DiscoverQuery inLanguage(DiscoverQuery q, String lang) {
    final name = discoverLanguages[lang]!;
    return DiscoverQuery(
      text: '${q.text} in ${name.toLowerCase()}',
      term: q.term,
      why: '${q.why}, in $name',
      language: lang,
    );
  }

  // English off: only Hindi/Marathi versions of the best queries, in the languages picked.
  final others = [
    for (final l in const ['hi', 'mr'])
      if (languages.contains(l)) l,
  ];
  if (!languages.contains('en')) {
    return [
      for (final q in picked.take(others.length == 1 ? 4 : 2))
        for (final l in others) inLanguage(q, l),
    ].take(maxDiscoverQueries).toList();
  }
  // English on: the strongest query again in each language the user saves at least 2 recipes in.
  final extra = [
    if (picked.isNotEmpty)
      for (final l in others)
        if ((profile.languages[l] ?? 0) >= 2) inLanguage(picked.first, l),
  ];
  return [...picked.take(maxDiscoverQueries - extra.length), ...extra];
}

String _title(String s) => s.split(' ').map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1)).join(' ');
