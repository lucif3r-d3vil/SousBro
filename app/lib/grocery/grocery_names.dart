// Name matching for the grocery list: "Tomatoes, chopped" and "tomato" are one item.

final _splitter = RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true);

/// Phrases about how much, not what ("salt to taste", "oil for frying").
final _amountPhrases = RegExp(
  r'\b(to taste|as needed|as required|as per taste|as per need|for garnish(ing)?|for frying|for greasing|'
  r'for serving|for tempering)\b|स्वादानुसार|आवश्यकतानुसार|चवीनुसार|आवडीनुसार',
  caseSensitive: false,
);

String _strip(String name) {
  var s = name.replaceAll(RegExp(r'\([^)]*\)'), ' ').replaceAll(_amountPhrases, ' ');
  final comma = s.indexOf(',');
  if (comma > 0) s = s.substring(0, comma);
  return s;
}

/// Words that describe how an item is cut or prepared, not what to buy.
const _prepWords = {
  'chopped',
  'finely',
  'roughly',
  'coarsely',
  'thinly',
  'fresh',
  'freshly',
  'sliced',
  'diced',
  'minced',
  'grated',
  'crushed',
  'large',
  'medium',
  'small',
  'big',
  'ripe',
  'boiled',
  'peeled',
  'melted',
  'softened',
  'warm',
  'hot',
  'cold',
  'lukewarm',
  'cubed',
  'halved',
  'quartered',
  'shredded',
  'mashed',
  'soaked',
  'washed',
  'rinsed',
  'deseeded',
  'seeded',
  'trimmed',
  'packed',
  'heaped',
  'level',
  'optional',
  'about',
  'of',
  'a',
  'an',
  'the',
  'and',
  'some',
  'few',
};

/// Plurals that the general rules get wrong.
const _irregular = {
  'chillies': 'chilli',
  'chilies': 'chili',
  'leaves': 'leaf',
  'potatoes': 'potato',
  'tomatoes': 'tomato',
  'mangoes': 'mango',
  'knives': 'knife',
  'loaves': 'loaf',
  'molasses': 'molasses',
  'hummus': 'hummus',
  'couscous': 'couscous',
  'asparagus': 'asparagus',
  'peas': 'pea',
};

/// Names that mean the same thing to a shopper (English, Hindi and Marathi). Keys and values
/// are normalized (singular, lowercase).
const _synonyms = {
  'cilantro': 'coriander leaf',
  'kothimbir': 'coriander leaf',
  'dhania leaf': 'coriander leaf',
  'hara dhania': 'coriander leaf',
  'coriander': 'coriander leaf',
  'cumin seed': 'jeera',
  'cumin': 'jeera',
  'jira': 'jeera',
  'turmeric': 'haldi',
  'turmeric powder': 'haldi',
  'haldi powder': 'haldi',
  'halad': 'haldi',
  'gram flour': 'besan',
  'chickpea flour': 'besan',
  'semolina': 'rava',
  'sooji': 'rava',
  'suji': 'rava',
  'cottage cheese': 'paneer',
  'pigeon pea': 'toor dal',
  'tuvar dal': 'toor dal',
  'toovar dal': 'toor dal',
  'arhar dal': 'toor dal',
  'curd': 'yogurt',
  'dahi': 'yogurt',
  'yoghurt': 'yogurt',
  'kanda': 'onion',
  'pyaz': 'onion',
  'aloo': 'potato',
  'batata': 'potato',
  'tamatar': 'tomato',
  'adrak': 'ginger',
  'aale': 'ginger',
  'lehsun': 'garlic',
  'lasun': 'garlic',
  'green chili': 'green chilli',
  'hirvi mirchi': 'green chilli',
  'hari mirch': 'green chilli',
  'kadhipatta': 'curry leaf',
  'kadipatta': 'curry leaf',
  'kadi patta': 'curry leaf',
  'rai': 'mustard seed',
  'mohari': 'mustard seed',
  'hing': 'asafoetida',
  'heeng': 'asafoetida',
};

String singular(String word) {
  if (_irregular[word] case final s?) return s;
  if (word.length <= 3 || !RegExp(r'^[a-z]+$').hasMatch(word)) return word;
  if (word.endsWith('ies')) return '${word.substring(0, word.length - 3)}y';
  if (word.endsWith('oes')) return word.substring(0, word.length - 2);
  if (RegExp(r'(ch|sh|ss|x)es$').hasMatch(word)) return word.substring(0, word.length - 2);
  if (word.endsWith('s') && !RegExp(r'(ss|us|is)$').hasMatch(word)) return word.substring(0, word.length - 1);
  return word;
}

/// "Tomatoes, finely chopped (about 2)" -> "tomato". Lowercase, singular, no prep words,
/// synonyms folded together ("kothimbir" and "cilantro" -> "coriander leaf").
String normalizeName(String name) {
  final words = [
    for (final w in _strip(name).toLowerCase().split(_splitter))
      if (w.isNotEmpty && !_prepWords.contains(w)) singular(w),
  ];
  if (words.isEmpty) return name.trim().toLowerCase();
  final joined = words.join(' ');
  return _synonyms[joined] ?? joined;
}

/// The name to show: the item as written, without notes and prep words ("Onions, sliced" -> "Onions").
String displayName(String name) {
  final words = [
    for (final w in _strip(name).split(RegExp(r'\s+')))
      if (w.isNotEmpty && !_prepWords.contains(w.toLowerCase())) w,
  ];
  final out = words.join(' ').trim();
  if (out.isEmpty) return name.trim();
  return out[0].toUpperCase() + out.substring(1);
}

/// Pantry staples left out of generated lists unless the user changes them.
const defaultPantryStaples = ['salt', 'water', 'sugar', 'oil'];

/// Plain words in front of a staple that still mean the staple ("cooking oil", "table salt").
const _genericQualifiers = {'cooking', 'vegetable', 'refined', 'table', 'white', 'plain', 'drinking', 'tap', 'fine'};

/// Whether [name] is one of [staples]: same normalized name, or a staple with a generic word in
/// front ("vegetable oil", "table salt"). "Sesame oil" and "brown sugar" still go on the list.
bool isPantryStaple(String name, Iterable<String> staples) {
  final key = normalizeName(name);
  for (final staple in staples) {
    final s = normalizeName(staple);
    if (s.isEmpty) continue;
    if (key == s) return true;
    if (key.endsWith(' $s')) {
      final front = key.substring(0, key.length - s.length - 1).split(' ');
      if (front.every(_genericQualifiers.contains)) return true;
    }
  }
  return false;
}
