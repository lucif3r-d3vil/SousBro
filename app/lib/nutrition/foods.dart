/// The bundled nutrition table (assets/nutrition/foods.json, built by
/// scripts/nutrition/build_nutrition.py from USDA FoodData Central) and offline matching of
/// ingredient names to its foods.
library;

import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import '../grocery/grocery_names.dart';

const nutritionAsset = 'assets/nutrition/foods.json';

/// kcal and grams of protein, carbohydrate, fat and fibre.
class Macros {
  const Macros({this.kcal = 0, this.protein = 0, this.carbs = 0, this.fat = 0, this.fibre = 0});

  static const zero = Macros();

  final double kcal;
  final double protein;
  final double carbs;
  final double fat;
  final double fibre;

  Macros operator +(Macros o) => Macros(
    kcal: kcal + o.kcal,
    protein: protein + o.protein,
    carbs: carbs + o.carbs,
    fat: fat + o.fat,
    fibre: fibre + o.fibre,
  );

  Macros operator *(double f) =>
      Macros(kcal: kcal * f, protein: protein * f, carbs: carbs * f, fat: fat * f, fibre: fibre * f);

  @override
  bool operator ==(Object other) =>
      other is Macros &&
      other.kcal == kcal &&
      other.protein == protein &&
      other.carbs == carbs &&
      other.fat == fat &&
      other.fibre == fibre;

  @override
  int get hashCode => Object.hash(kcal, protein, carbs, fat, fibre);

  @override
  String toString() => 'Macros($kcal kcal, P $protein, C $carbs, F $fat, fibre $fibre)';
}

/// One food of the table, per 100 g.
class Food {
  const Food({
    required this.id,
    required this.name,
    this.synonyms = const [],
    required this.source,
    required this.fdcId,
    required this.description,
    this.proxy = false,
    required this.per100g,
    this.gramsPerMl,
    this.pieces = const {},
    this.label,
    this.removed,
  });

  /// Stable id ("green-chilli"): what mappings store and what the AI picks.
  final String id;
  final String name;
  final List<String> synonyms;

  /// sr = SR Legacy, fd = Foundation, fn = FNDDS.
  final String source;
  final int fdcId;

  /// The USDA food it comes from ("Onions, raw").
  final String description;

  /// USDA has no entry for this food: [description] is the closest one.
  final bool proxy;
  final Macros per100g;
  final double? gramsPerMl;

  /// Grams per piece by size or kind: piece, small, medium, large, clove, slice, stick, inch …
  final Map<String, double> pieces;

  /// Short text for "matched to" when the USDA description reads badly ("queso fresco").
  final String? label;

  /// Not eaten: "always" (strained out, like tea leaves) or "whole" (whole spices taken out
  /// before eating, only when the line says "whole").
  final String? removed;

  /// "≈ paneer (matched to: cheese, paneer)" for proxies; "onion (matched to: onions, raw)".
  String get matchLabel => '${proxy ? '≈ ' : ''}$name (matched to: ${label ?? description.toLowerCase()})';

  static Food fromJson(Map<String, Object?> j) {
    final v = (j['per100'] as List).map((e) => (e as num?)?.toDouble() ?? 0).toList();
    return Food(
      id: j['id'] as String,
      name: j['name'] as String,
      synonyms: [for (final s in (j['syn'] as List? ?? const [])) s as String],
      source: j['src'] as String,
      fdcId: j['fdc'] as int,
      description: j['desc'] as String,
      proxy: j['proxy'] == true,
      per100g: Macros(kcal: v[0], protein: v[1], carbs: v[2], fat: v[3], fibre: v[4]),
      gramsPerMl: (j['ml'] as num?)?.toDouble(),
      label: j['label'] as String?,
      removed: j['removed'] as String?,
      pieces: {for (final e in ((j['pc'] as Map?) ?? const {}).entries) e.key as String: (e.value as num).toDouble()},
    );
  }
}

/// Words saying an ingredient is already cooked: "boiled chickpeas" are not dry chickpeas.
final _cookedWords = RegExp(r'\b(boiled|cooked|canned|tinned|leftover|steamed)\b', caseSensitive: false);

/// The name a nutrition match is stored under: the grocery list's normalized name, with
/// "cooked " in front when the line says it is already cooked.
String nutritionKey(String item) {
  final base = normalizeName(item);
  if (!_cookedWords.hasMatch(item) || base.startsWith('cooked ')) return base;
  return 'cooked $base';
}

class FoodTable {
  FoodTable(this.foods, {this.fdcRelease = const {}}) {
    for (final f in foods) {
      _byId[f.id] = f;
    }
    // Names before synonyms, and names that normalize to themselves first, so "boiled potato"
    // (which normalizes to "potato") never takes "potato" from the potato.
    final entries = <(int, String, Food)>[
      for (final f in foods) ...[
        (normalizeName(f.name) == f.name ? 0 : 1, f.name, f),
        for (final s in f.synonyms) (normalizeName(s) == s.toLowerCase() ? 2 : 3, s, f),
      ],
    ];
    for (final (_, name, f) in entries..sort((a, b) => a.$1.compareTo(b.$1))) {
      _index.putIfAbsent(normalizeName(name), () => f);
      _index.putIfAbsent(name.toLowerCase(), () => f);
    }
  }

  final List<Food> foods;

  /// FDC release labels, for Settings > About.
  final Map<String, String> fdcRelease;
  final _byId = <String, Food>{};
  final _index = <String, Food>{};

  Food? byId(String id) => _byId[id];

  static FoodTable parse(String json) {
    final j = jsonDecode(json) as Map<String, Object?>;
    return FoodTable(
      [for (final f in j['foods'] as List) Food.fromJson((f as Map).cast<String, Object?>())],
      fdcRelease: {for (final e in ((j['fdc'] as Map?) ?? const {}).entries) e.key as String: e.value as String},
    );
  }

  static Future<FoodTable> load() async => parse(await rootBundle.loadString(nutritionAsset));

  /// The offline match for [item]: the name as written, the whole normalized name, then its longest part, rightmost first
  /// ("boneless chicken breast pieces" → "chicken breast"; "red chilli powder" as a whole).
  Food? match(String item) {
    final key = nutritionKey(item);
    final whole = _index[item.trim().toLowerCase()] ?? _index[key] ?? _index[normalizeName(item)];
    if (whole != null) return whole;
    final words = key.split(' ');
    for (var len = words.length - 1; len >= 1; len--) {
      for (var start = words.length - len; start >= 0; start--) {
        final f = _index[words.sublist(start, start + len).join(' ')];
        if (f != null) return f;
      }
    }
    return null;
  }

  /// Up to [max] foods that share words with [item], best first: the only foods the AI may
  /// choose from.
  List<Food> shortlist(String item, {int max = 8}) {
    final words = {
      ...normalizeName(item).split(' '),
      ...item.toLowerCase().split(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true)).map(singular),
    }.where((w) => w.length > 2).toSet();
    if (words.isEmpty) return const [];
    final scored = <(double, Food)>[];
    for (final f in foods) {
      var score = 0.0;
      final names = [f.name, ...f.synonyms].map((n) => n.toLowerCase()).toList();
      final nameWords = {for (final n in names) ...n.split(' ').map(singular)};
      final descWords = f.description
          .toLowerCase()
          .split(RegExp(r'[^a-z]+'))
          .where((w) => w.isNotEmpty)
          .map(singular)
          .toSet();
      for (final w in words) {
        if (nameWords.contains(w)) {
          score += 2;
        } else if (descWords.contains(w)) {
          score += 1;
        }
      }
      if (score > 0) scored.add((score - (f.proxy ? 0.1 : 0), f));
    }
    scored.sort((a, b) => b.$1 != a.$1 ? b.$1.compareTo(a.$1) : a.$2.id.compareTo(b.$2.id));
    return [for (final (_, f) in scored.take(max)) f];
  }
}
