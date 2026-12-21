import '../data/diet_mark.dart';
import '../data/recipe.dart';
import 'smart.dart';

enum RecipeSort {
  recent('Recent'),
  az('A–Z'),
  time('Time'),
  kcal('kcal');

  const RecipeSort(this.label);
  final String label;
}

/// Time filter: at most this many minutes (total, or prep + cook).
enum TimeLimit {
  min15(15),
  min30(30),
  min60(60);

  const TimeLimit(this.minutes);
  final int minutes;
  String get label => '≤ $minutes min';
}

/// The home list's and a cookbook's filter chips. Empty = everything.
class RecipeFilter {
  const RecipeFilter({this.diet, this.time, this.cuisine, this.source});

  final DietMark? diet;
  final TimeLimit? time;
  final String? cuisine; // compared case-insensitively
  final RecipeSource? source;

  bool get isEmpty => diet == null && time == null && cuisine == null && source == null;

  RecipeFilter copyWith({
    Object? diet = _keep,
    Object? time = _keep,
    Object? cuisine = _keep,
    Object? source = _keep,
  }) => RecipeFilter(
    diet: diet == _keep ? this.diet : diet as DietMark?,
    time: time == _keep ? this.time : time as TimeLimit?,
    cuisine: cuisine == _keep ? this.cuisine : cuisine as String?,
    source: source == _keep ? this.source : source as RecipeSource?,
  );

  static const _keep = Object();

  bool matches(RecipeSummary r) {
    if (diet != null && dietOf(r) != diet) return false;
    if (time != null && (r.totalMin == null || r.totalMin! <= 0 || r.totalMin! > time!.minutes)) return false;
    if (cuisine != null && r.cuisine?.trim().toLowerCase() != cuisine!.trim().toLowerCase()) return false;
    if (source != null && sourceOf(r) != source) return false;
    return true;
  }
}

/// The cuisines in [recipes], each once (first spelling wins), A–Z: the cuisine chips.
List<String> cuisinesIn(Iterable<RecipeSummary> recipes) {
  final seen = <String, String>{};
  for (final r in recipes) {
    final c = r.cuisine?.trim();
    if (c != null && c.isNotEmpty) seen.putIfAbsent(c.toLowerCase(), () => c);
  }
  return seen.values.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

/// The sources present in [recipes], in [RecipeSource] order: the source chips.
List<RecipeSource> sourcesIn(Iterable<RecipeSummary> recipes) {
  final present = {for (final r in recipes) sourceOf(r)};
  return [
    for (final s in RecipeSource.values)
      if (present.contains(s)) s,
  ];
}

/// Filters, then sorts. Recent: newest first (in a cookbook, by when it was added). A–Z by
/// title. Time and kcal: lowest first, recipes without a value last. Ties keep the input order.
/// [kcalOf] gives a recipe's estimate (per serving, else in all), or null without enough data.
List<RecipeSummary> sortAndFilter(
  List<RecipeSummary> recipes, {
  RecipeFilter filter = const RecipeFilter(),
  RecipeSort sort = RecipeSort.recent,
  double? Function(String id)? kcalOf,
}) {
  final list = [
    for (final (i, r) in recipes.indexed)
      if (filter.matches(r)) (i, r),
  ];
  int byNullable(num? a, num? b) => a == null ? (b == null ? 0 : 1) : (b == null ? -1 : a.compareTo(b));
  final kcal = {
    if (sort == RecipeSort.kcal)
      for (final (_, r) in list) r.id: kcalOf?.call(r.id),
  };
  list.sort((x, y) {
    final (a, b) = (x.$2, y.$2);
    final c = switch (sort) {
      RecipeSort.recent => byNullable(
        // Newest first; a missing date still goes last.
        _negated((a.addedAt ?? a.createdAt)?.millisecondsSinceEpoch),
        _negated((b.addedAt ?? b.createdAt)?.millisecondsSinceEpoch),
      ),
      RecipeSort.az => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      RecipeSort.time => byNullable(a.totalMin, b.totalMin),
      RecipeSort.kcal => byNullable(kcal[a.id], kcal[b.id]),
    };
    return c != 0 ? c : x.$1.compareTo(y.$1);
  });
  return [for (final (_, r) in list) r];
}

int? _negated(int? v) => v == null ? null : -v;
