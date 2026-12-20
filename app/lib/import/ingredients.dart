/// Deterministic ingredient-line parser: raw text -> quantity / quantityMax / unit / item / note.
///
/// A line-by-line port of the Python server's sousbro/postprocess/ingredients.py. Both are checked
/// against the same cases (test/fixtures/ingredient_cases.json). Rule-based on purpose: scaling
/// depends on these numbers, so the same input must always give the same output. `raw` is never
/// changed. When a line can't be parsed, the structured fields stay empty and `item` is the raw text.
library;

import '../data/recipe.dart';

// -- units -----------------------------------------------------------------------------

/// Canonical unit -> aliases (lowercase; matched case-insensitively except the T/t pair).
const Map<String, List<String>> _units = {
  // metric
  'mg': ['mg', 'milligram', 'milligrams'],
  'g': ['g', 'gm', 'gms', 'gr', 'gram', 'grams', 'gramme', 'grammes'],
  'kg': ['kg', 'kgs', 'kilo', 'kilos', 'kilogram', 'kilograms'],
  'ml': ['ml', 'mls', 'millilitre', 'millilitres', 'milliliter', 'milliliters'],
  'cl': ['cl', 'centilitre', 'centilitres', 'centiliter', 'centiliters'],
  'dl': ['dl', 'decilitre', 'decilitres', 'deciliter', 'deciliters'],
  'l': ['l', 'ltr', 'ltrs', 'litre', 'litres', 'liter', 'liters'],
  // US / imperial
  'tsp': ['tsp', 'tsps', 'teaspoon', 'teaspoons', 'tspn'],
  'tbsp': ['tbsp', 'tbsps', 'tbs', 'tbl', 'tablespoon', 'tablespoons', 'tbspn'],
  'cup': ['cup', 'cups', 'c'],
  'fl oz': ['fl oz', 'fl. oz', 'fluid ounce', 'fluid ounces'],
  'oz': ['oz', 'ounce', 'ounces'],
  'lb': ['lb', 'lbs', 'pound', 'pounds'],
  'pint': ['pint', 'pints', 'pt'],
  'quart': ['quart', 'quarts', 'qt'],
  'gallon': ['gallon', 'gallons', 'gal'],
  'stick': ['stick', 'sticks'],
  // small amounts
  'pinch': ['pinch', 'pinches', 'chutki'],
  'dash': ['dash', 'dashes'],
  'splash': ['splash', 'splashes'],
  'handful': ['handful', 'handfuls', 'mutthi'],
  'drop': ['drop', 'drops'],
  // counts / pieces
  'clove': ['clove', 'cloves'],
  'sprig': ['sprig', 'sprigs'],
  'bunch': ['bunch', 'bunches'],
  'can': ['can', 'cans', 'tin', 'tins'],
  'slice': ['slice', 'slices'],
  'piece': ['piece', 'pieces'],
  'stalk': ['stalk', 'stalks'],
  'head': ['head', 'heads'],
  'packet': ['packet', 'packets', 'pack', 'packs', 'package', 'packages'],
  'inch': ['inch', 'inches', 'inch piece', 'inch pieces'],
  // Indian kitchen measures
  'katori': ['katori', 'katoris', 'vati'],
  'bowl': ['bowl', 'bowls'],
  'glass': ['glass', 'glasses'],
  'spoon': ['spoon', 'spoons', 'chammach', 'chamach'],
};

final Map<String, String> _aliasToUnit = {
  for (final e in _units.entries)
    for (final alias in e.value) alias: e.key,
};

/// Longest alias first, so "tbsp" wins over "t" and "fl oz" over "fl".
final RegExp _unitRe = () {
  final aliases = _aliasToUnit.keys.toList();
  // Stable sort by length, descending (same order as Python's sorted(key=len, reverse=True)).
  final indexed = [for (var i = 0; i < aliases.length; i++) (i, aliases[i])]
    ..sort((a, b) => b.$2.length != a.$2.length ? b.$2.length - a.$2.length : a.$1 - b.$1);
  final alternation = [for (final (_, a) in indexed) RegExp.escape(a), 't'].join('|');
  return RegExp('^(?<unit>$alternation)\\.?(?![a-z])', caseSensitive: false);
}();

/// Indian count words after a number mean "this many", not a unit: "1 no. green chilli",
/// "2 nos onions", "3 pcs eggs". "no" needs its dot so "no salt" style text is never touched.
final _countWordRe = RegExp(r'^(?:no\.|nos\.?|pcs?\.?)(?![a-z])\s*', caseSensitive: false);

/// Units that make sense without a number: "pinch of salt", "handful of coriander".
const _unitlessOk = {'pinch', 'dash', 'splash', 'handful'};

// -- numbers ---------------------------------------------------------------------------

const Map<String, String> _unicodeFractions = {
  '½': '1/2', '⅓': '1/3', '⅔': '2/3', '¼': '1/4', '¾': '3/4', '⅕': '1/5', '⅖': '2/5', //
  '⅗': '3/5', '⅘': '4/5', '⅙': '1/6', '⅚': '5/6', '⅛': '1/8', '⅜': '3/8', '⅝': '5/8', //
  '⅞': '7/8',
};

const Map<String, double> _wordNumbers = {
  'a': 1, 'an': 1, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, //
  'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10, 'eleven': 11, 'twelve': 12, 'half': 0.5,
};

// Python's \d matches any Unicode decimal digit (Devanagari, Arabic-Indic, fullwidth...).
const _d = r'\p{Nd}';
const _num = '(?:$_d+\\s+$_d+/$_d+|$_d+/$_d+|$_d+(?:\\.$_d+)?)';
final _qtyRe = RegExp(
  '^(?<min>$_num)(?:\\s*(?:-|\u2013|\u2014|to|or)\\s*(?<max>$_num))?(?![$_d/])',
  caseSensitive: false,
  unicode: true,
);
final _wordQtyRe = RegExp(
  '^(?<word>${_wordNumbers.keys.join('|')})\\s+(?:of\\s+)?(?=\\S)',
  caseSensitive: false,
  unicode: true,
);

// -- notes -----------------------------------------------------------------------------

final _toTasteRe = RegExp(
  r'[,(]?\s*(?:or\s+)?(?<phrase>to taste|as needed|as required|as per taste|'
  r'according to taste|for garnish(?:ing)?|for serving|to serve|optional)\s*\)?\s*$',
  caseSensitive: false,
);
final _parenRe = RegExp(r'\(([^()]*)\)');
final _leadingParenRe = RegExp(r'^\(([^()]*)\)\s*');
final _sizeRe = RegExp(
  r'^(?<size>extra[- ]large|extra[- ]small|small|medium|large|big|jumbo|heaped|heaping|level)'
  r'\s+(?=\S)',
  caseSensitive: false,
);

/// Count units that often come after the item: "1 small garlic clove", "2 celery stalks".
const _trailingUnits = {'clove', 'sprig', 'stalk', 'head', 'bunch'};

// Python's \w and \b are Unicode-aware; spell them out so "café" counts as one word.
const _w = r'[\p{L}\p{N}_]';
final _conjunctionRe = RegExp('(?<!$_w)(?:or|and)(?!$_w)', caseSensitive: false, unicode: true);
final _prepWordRe = RegExp('^$_w+(?:ed|ly)\$', caseSensitive: false, unicode: true); // chopped, finely...
final _ofPrefixRe = RegExp(r'^of\s+', caseSensitive: false);
final _spacesRe = RegExp(r'\s+');

/// "1½" -> "1 1/2", "⅓" -> "1/3", fraction slash -> "/".
String normalizeFractions(String text) {
  var out = text.replaceAll('\u2044', '/');
  for (final MapEntry(key: char, value: ascii) in _unicodeFractions.entries) {
    out = out.replaceAllMapped(
      RegExp('($_d)\\s*${RegExp.escape(char)}', unicode: true),
      (m) => '${m[1]} $ascii',
    );
    out = out.replaceAll(char, ascii);
  }
  return out;
}

/// Value of a Unicode decimal digit (\p{Nd}). Digits come in runs of ten starting at zero.
int _digitValue(int rune) {
  const ascii0 = 0x30;
  if (rune >= ascii0 && rune <= ascii0 + 9) return rune - ascii0;
  final isDigit = RegExp(r'^\p{Nd}$', unicode: true);
  var start = rune;
  while (isDigit.hasMatch(String.fromCharCode(start - 1))) {
    start--;
  }
  return (rune - start) % 10;
}

/// Exact rational from "12", "1.5" or "1/2" (Python's Fraction), or null.
(BigInt, BigInt)? _fraction(String part) {
  BigInt? integer(String s) {
    if (s.isEmpty) return null;
    var v = BigInt.zero;
    for (final r in s.runes) {
      v = v * BigInt.from(10) + BigInt.from(_digitValue(r));
    }
    return v;
  }

  final slash = part.indexOf('/');
  if (slash >= 0) {
    final n = integer(part.substring(0, slash));
    final d = integer(part.substring(slash + 1));
    if (n == null || d == null || d == BigInt.zero) return null;
    return (n, d);
  }
  final dot = part.indexOf('.');
  if (dot < 0) {
    final n = integer(part);
    return n == null ? null : (n, BigInt.one);
  }
  final whole = integer(part.substring(0, dot));
  final frac = part.substring(dot + 1);
  final fracVal = integer(frac);
  if (whole == null || fracVal == null) return null;
  final den = BigInt.from(10).pow(frac.length);
  return (whole * den + fracVal, den);
}

/// "1 1/2" -> 1.5. Sums exactly, then converts once, like Python's float(sum(Fraction(...))).
double? _toNumber(String token) {
  var num = BigInt.zero;
  var den = BigInt.one;
  for (final part in token.trim().split(_spacesRe)) {
    final f = _fraction(part);
    if (f == null) return null;
    num = num * f.$2 + f.$1 * den;
    den = den * f.$2;
  }
  return num / den; // BigInt division gives the correctly rounded double
}

(String?, String) _matchUnit(String text, {required bool hasQuantity}) {
  final match = _unitRe.firstMatch(text);
  if (match == null) return (null, text);
  final alias = match.namedGroup('unit')!;
  // T = tablespoon, t = teaspoon (case matters for these two only).
  final unit = alias == 'T' ? 'tbsp' : (alias == 't' ? 'tsp' : _aliasToUnit[alias.toLowerCase()]);
  if (unit == null || (!hasQuantity && !_unitlessOk.contains(unit))) return (null, text);
  var rest = _pyLstrip(text.substring(match.end));
  rest = rest.replaceFirst(_ofPrefixRe, '');
  return (unit, rest);
}

/// Split "onion, finely chopped" at the first comma, but keep lists together:
/// "paprika, sumac, or za'atar" and "salt, pepper and cumin" stay one item.
(String, String) _splitItemAndNote(String text) {
  final parts = text.split(',');
  for (var j = 1; j < parts.length; j++) {
    final part = parts[j].trim();
    final words = _pySplit(part.replaceAll(_conjunctionRe, ' '));
    // List elements are short and don't end in a preparation word ("peeled",
    // "skin and bones removed"). Only the last word counts: "smoked paprika" is a list item.
    if (words.isEmpty || words.length > 4 || _prepWordRe.hasMatch(words.last)) break;
    // "A, B, or C" (conjunction leads the 3rd+ part) or "A, B and C" (inside the part)
    final conj = _conjunctionRe.firstMatch(part);
    if (conj != null && (j >= 2 || conj.start > 0)) {
      return (parts.sublist(0, j + 1).join(','), parts.sublist(j + 1).join(','));
    }
  }
  return (parts[0], parts.sublist(1).join(','));
}

String _clean(String text) => _strip(text.replaceAll(_spacesRe, ' '), ' ,;-\u2013\u2014:');

/// Python's str.strip(chars).
String _strip(String text, String chars) => _rstrip(_lstrip(text, chars), chars);

String _lstrip(String text, String chars) {
  var i = 0;
  while (i < text.length && chars.contains(text[i])) {
    i++;
  }
  return text.substring(i);
}

String _rstrip(String text, String chars) {
  var i = text.length;
  while (i > 0 && chars.contains(text[i - 1])) {
    i--;
  }
  return text.substring(0, i);
}

/// Python's str.lstrip() (whitespace).
String _pyLstrip(String text) => text.trimLeft();

/// Python's str.split() (on whitespace runs, no empty parts).
List<String> _pySplit(String text) {
  final t = text.trim();
  return t.isEmpty ? const [] : t.split(_spacesRe);
}

/// Parse one ingredient line. Never throws for normal text; never drops `raw`.
Ingredient parseIngredient(String rawLine) {
  final raw = rawLine.trim();
  var text = _lstrip(normalizeFractions(raw).trim(), '-•*▢☐□ ').trim();
  final notes = <String>[];
  String? tasteNote;

  // "salt, to taste" / "coriander (optional)"
  final taste = _toTasteRe.firstMatch(text);
  if (taste != null && taste.start > 0) {
    tasteNote = taste.namedGroup('phrase')!.toLowerCase();
    text = text.substring(0, taste.start);
  }

  double? quantity;
  double? quantityMax;
  final match = _qtyRe.firstMatch(text);
  if (match != null) {
    quantity = _toNumber(match.namedGroup('min')!);
    final max = match.namedGroup('max');
    if (max != null) quantityMax = _toNumber(max);
    text = _pyLstrip(text.substring(match.end));
  } else {
    final word = _wordQtyRe.firstMatch(text);
    if (word != null) {
      final candidateRest = text.substring(word.end);
      final (unitAfter, _) = _matchUnit(candidateRest, hasQuantity: true);
      final w = word.namedGroup('word')!.toLowerCase();
      final isArticle = w == 'a' || w == 'an';
      // "a" / "an" count as 1 only before a unit or size ("a pinch of salt",
      // "a large onion"), not on their own ("a few curry leaves").
      if (unitAfter != null || _sizeRe.hasMatch(candidateRest) || !isArticle) {
        quantity = _wordNumbers[w];
        text = candidateRest;
      }
    }
  }

  if (quantity == null) quantityMax = null;
  if (quantityMax != null && quantity != null && quantityMax <= quantity) quantityMax = null;

  // "1 (14 oz) can tomatoes": size in parentheses before the unit
  final leadingParen = _leadingParenRe.firstMatch(text);
  if (quantity != null && leadingParen != null) {
    notes.insert(0, leadingParen[1]!.trim());
    text = text.substring(leadingParen.end);
  }

  final countWord = quantity != null ? _countWordRe.firstMatch(text) : null;
  if (countWord != null) text = text.substring(countWord.end);

  // "1 small garlic clove" / "2 large eggs": the size word becomes a note
  final size = quantity != null ? _sizeRe.firstMatch(text) : null;
  if (size != null) {
    notes.add(size.namedGroup('size')!.toLowerCase());
    text = text.substring(size.end);
  }

  String? unit;
  (unit, text) = _matchUnit(text, hasQuantity: quantity != null);

  // Parentheses become notes: "onion (about 1 medium)"
  final parens = [
    for (final m in _parenRe.allMatches(text))
      if (m[1]!.trim().isNotEmpty) m[1]!.trim(),
  ];
  text = text.replaceAll(_parenRe, ' ');

  // Text after the first comma is a note: "onion, finely chopped"
  final (itemPart, afterComma) = _splitItemAndNote(text);
  var item = _clean(itemPart);

  // "garlic clove" -> unit clove, item garlic
  if (unit == null && quantity != null) {
    final cut = item.lastIndexOf(' ');
    final head = cut < 0 ? '' : item.substring(0, cut);
    final last = cut < 0 ? item : item.substring(cut + 1);
    final (trailing, leftover) = _matchUnit(last, hasQuantity: true);
    if (head.isNotEmpty && _trailingUnits.contains(trailing) && leftover.isEmpty) {
      unit = trailing;
      item = _clean(head);
    }
  }
  notes.addAll([_clean(afterComma), ...parens]);
  if (tasteNote != null) notes.add(tasteNote);

  if (item.isEmpty) return Ingredient(raw: raw, item: raw);
  final note = [
    for (final n in notes)
      if (_clean(n).isNotEmpty) _clean(n),
  ].join('; ');
  return Ingredient(
    raw: raw,
    quantity: quantity,
    quantityMax: quantityMax,
    unit: unit,
    item: item,
    note: note.isEmpty ? null : note,
  );
}
