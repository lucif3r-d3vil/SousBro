import '../cook/scale.dart';
import '../data/recipe.dart';
import '../ui/format.dart';
import 'aisles.dart';
import 'grocery_names.dart';

/// A recipe an item comes from.
class GrocerySource {
  const GrocerySource(this.recipeId, this.title);
  final String recipeId;
  final String title;

  Map<String, Object?> toJson() => {'id': recipeId, 'title': title};
  factory GrocerySource.fromJson(Map<String, dynamic> j) => GrocerySource(j['id'] as String, j['title'] as String);

  @override
  bool operator ==(Object other) => other is GrocerySource && other.recipeId == recipeId;
  @override
  int get hashCode => recipeId.hashCode;
}

/// A recipe to shop for, scaled by [factor] (an entry's servings over the recipe's).
class GroceryInput {
  const GroceryInput(this.recipe, {this.factor = 1});
  final Recipe recipe;
  final double factor;
}

/// One line of the list, generated or added by hand.
class GroceryItem {
  const GroceryItem({
    required this.id,
    required this.key,
    required this.name,
    required this.aisle,
    this.amount,
    this.checked = false,
    this.manual = false,
    this.sources = const [],
    this.position = 0,
  });

  final String id;

  /// [normalizeName] of the name: merging, ticks and aisle choices go by it.
  final String key;
  final String name;
  final Aisle aisle;

  /// "500 g", "200 g + 1 cup"; null for "to taste" items and items without an amount.
  final String? amount;
  final bool checked;
  final bool manual;
  final List<GrocerySource> sources;
  final int position;

  GroceryItem copyWith({String? id, Aisle? aisle, bool? checked, int? position}) => GroceryItem(
    id: id ?? this.id,
    key: key,
    name: name,
    aisle: aisle ?? this.aisle,
    amount: amount,
    checked: checked ?? this.checked,
    manual: manual,
    sources: sources,
    position: position ?? this.position,
  );
}

// -- amounts ------------------------------------------------------------------------------

/// Units that add up after converting to a base unit. Metric and US cups don't mix: 1 cup
/// isn't a round number of ml, so "200 ml + 1 cup" stays as written.
const _families = <String, (String, Map<String, double>)>{
  'mass': ('g', {'mg': 0.001, 'g': 1, 'kg': 1000}),
  'volume': ('ml', {'ml': 1, 'cl': 10, 'dl': 100, 'l': 1000}),
  'spoons': ('tsp', {'tsp': 1, 'tbsp': 3, 'cup': 48}),
  'us mass': ('oz', {'oz': 1, 'lb': 16}),
};

(String, double) _toBase(String? unit) {
  if (unit != null) {
    for (final e in _families.entries) {
      if (e.value.$2[unit] case final per?) return (e.key, per);
    }
  }
  // Same unit adds up as is (2 clove + 1 clove); no unit is a count.
  return ('unit:${unit ?? ''}', 1);
}

class _Sum {
  double min = 0, max = 0;
  bool range = false;
}

bool _nice(double v) => (v - roundNice(v)).abs() < 0.01;

String _fmt(double v, String unit) => '${formatQuantity(roundNice(v))} $unit';

/// A total in a family, in the unit that reads best: 1500 g -> 1.5 kg, 6 tsp -> 2 tbsp.
String _formatFamily(String family, double v) {
  switch (family) {
    case 'mass':
      return v >= 1000 ? '${formatQuantity((v / 100).round() / 10)} kg' : _fmt(v, 'g');
    case 'volume':
      return v >= 1000 ? '${formatQuantity((v / 100).round() / 10)} l' : _fmt(v, 'ml');
    case 'us mass':
      return v >= 16 ? _fmt(v / 16, 'lb') : _fmt(v, 'oz');
    case 'spoons':
      if (v >= 12 && _nice(v / 48)) return _fmt(v / 48, 'cup');
      if (v >= 3 && _nice(v / 3)) return _fmt(v / 3, 'tbsp');
      return _fmt(v, 'tsp');
  }
  final unit = family.substring('unit:'.length);
  final q = formatQuantity(roundNice(v));
  return unit.isEmpty ? q : '$q $unit';
}

String _formatSum(String family, _Sum s) {
  if (!s.range) return _formatFamily(family, s.min);
  final lo = _formatFamily(family, s.min), hi = _formatFamily(family, s.max);
  // "2–3 clove" when both ends use the same unit.
  final loParts = lo.split(' '), hiParts = hi.split(' ');
  if (loParts.length > 1 && loParts.sublist(1).join(' ') == hiParts.sublist(1).join(' ')) {
    return '${loParts.first}–$hi';
  }
  return '$lo–$hi';
}

class _Acc {
  _Acc(this.name);
  final String name;
  final sums = <String, _Sum>{}; // family -> total, in first-seen order
  final sources = <GrocerySource>{};
}

/// Merges the ingredients of [inputs] into one list: identical items (by [normalizeName])
/// become one line, amounts in the same unit family add up, others are listed together
/// ("200 g + 1 cup"). "To taste" and amount-less items appear once with no amount. Items in
/// [pantry] are left out. Sorted by aisle, then name. Ids are left empty for the caller.
List<GroceryItem> buildGroceryList(
  List<GroceryInput> inputs, {
  Iterable<String> pantry = defaultPantryStaples,
  Map<String, Aisle> overrides = const {},
}) {
  final acc = <String, _Acc>{};
  for (final input in inputs) {
    final r = input.recipe;
    for (final g in r.ingredientGroups) {
      for (final i in g.items) {
        final name = i.item.trim().isEmpty ? i.raw : i.item;
        if (name.trim().isEmpty || isPantryStaple(name, pantry)) continue;
        final key = normalizeName(name);
        final a = acc.putIfAbsent(key, () => _Acc(displayName(name)));
        a.sources.add(GrocerySource(r.id, r.title));
        if (i.quantity == null || isToTaste(i)) continue;
        final (family, per) = _toBase(i.unit);
        final f = input.factor;
        final s = a.sums.putIfAbsent(family, _Sum.new);
        s.min += i.quantity! * per * f;
        s.max += (i.quantityMax ?? i.quantity!) * per * f;
        if (i.quantityMax != null) s.range = true;
      }
    }
  }
  final items = [
    for (final MapEntry(key: key, value: a) in acc.entries)
      GroceryItem(
        id: '',
        key: key,
        name: a.name,
        aisle: aisleFor(a.name, overrides: overrides),
        amount: a.sums.isEmpty ? null : [for (final e in a.sums.entries) _formatSum(e.key, e.value)].join(' + '),
        sources: a.sources.toList(),
      ),
  ]..sort(compareItems);
  return [for (final (n, i) in items.indexed) i.copyWith(position: n)];
}

/// Aisle order, then name.
int compareItems(GroceryItem a, GroceryItem b) {
  final byAisle = a.aisle.index.compareTo(b.aisle.index);
  return byAisle != 0 ? byAisle : a.name.toLowerCase().compareTo(b.name.toLowerCase());
}

/// Regenerating keeps ticks: an item still on the new list (same name and aisle) stays ticked.
List<GroceryItem> carryTicks(List<GroceryItem> fresh, List<GroceryItem> old) {
  final ticked = {
    for (final o in old)
      if (o.checked && !o.manual) '${o.key}|${o.aisle.name}',
  };
  return [for (final f in fresh) f.copyWith(checked: ticked.contains('${f.key}|${f.aisle.name}'))];
}

/// Plain text for the share sheet (WhatsApp and the like): items still to buy, by aisle.
String shareText(List<GroceryItem> items) {
  final open = items.where((i) => !i.checked).toList()..sort(compareItems);
  final out = StringBuffer('Grocery list');
  Aisle? aisle;
  for (final i in open) {
    if (i.aisle != aisle) {
      aisle = i.aisle;
      out.write('\n\n${aisle.label}');
    }
    out.write('\n• ${i.name}${i.amount == null ? '' : ' — ${i.amount}'}');
  }
  if (open.isEmpty) out.write('\n\nNothing left to buy.');
  return out.toString();
}
