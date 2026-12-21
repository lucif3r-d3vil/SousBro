/// Offline ingredient checks for Ask Bro: does a name match something the user has, wants to
/// avoid, or can't eat on their diet? Names are normalized like the grocery list
/// ([normalizeName]: singular, prep words dropped, English/Hindi/Marathi synonyms folded).
library;

import '../data/diet_mark.dart';
import '../data/recipe.dart';
import '../grocery/grocery_names.dart';
import 'ask_query.dart';

final _splitter = RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true);

/// The words of [name], each normalized on its own (so "Kanda" -> "onion", "Tomatoes" -> "tomato").
/// Multi-word synonyms fold too ("hari mirch" -> "green chilli").
List<String> nameTokens(String name) {
  final whole = normalizeName(name);
  final tokens = <String>[];
  for (final w in name.toLowerCase().split(_splitter)) {
    if (w.isEmpty) continue;
    final n = normalizeName(w);
    tokens.addAll(n.split(' ').where((t) => t.isNotEmpty));
  }
  // The whole-name form catches multi-word synonyms ("hari mirch" -> "green chilli").
  return [...tokens, '|', ...whole.split(' ')];
}

bool _containsPhrase(List<String> tokens, List<String> phrase) {
  if (phrase.isEmpty) return false;
  for (var i = 0; i + phrase.length <= tokens.length; i++) {
    var ok = true;
    for (var j = 0; j < phrase.length; j++) {
      if (tokens[i + j] != phrase[j]) {
        ok = false;
        break;
      }
    }
    if (ok) return true;
  }
  return false;
}

/// Names that mean the same thing for avoiding ("peanut" also catches "moongphali"), and words
/// that stand for a group ("nuts", "dairy"). Keys and values are normalized.
const _avoidGroups = <String, List<String>>{
  'peanut': [
    'peanut',
    'groundnut',
    'moongphali',
    'mungfali',
    'moongfali',
    'shengdana',
    'shengdane',
    'मूंगफली',
    'शेंगदाणे',
    'शेंगदाणा',
  ],
  'cashew': ['cashew', 'kaju', 'काजू'],
  'almond': ['almond', 'badam', 'बादाम', 'बदाम'],
  'walnut': ['walnut', 'akhrot', 'अखरोट'],
  'pistachio': ['pistachio', 'pista', 'पिस्ता'],
  'nut': [
    'nut',
    'peanut',
    'groundnut',
    'moongphali',
    'mungfali',
    'shengdana',
    'cashew',
    'kaju',
    'almond',
    'badam',
    'walnut',
    'akhrot',
    'pistachio',
    'pista',
    'hazelnut',
    'pecan',
    'macadamia',
    'brazil nut',
    'pine nut',
    'chironji',
    'charoli',
    'praline',
    'marzipan',
  ],
  'sesame': ['sesame', 'til', 'tahini', 'gingelly', 'तिल', 'तीळ'],
  'coconut': ['coconut', 'nariyal', 'naral', 'khopra', 'copra', 'नारियल', 'नारळ'],
  'mushroom': ['mushroom', 'khumbi', 'alambi', 'alambe', 'मशरूम'],
  'milk': ['milk', 'doodh', 'dudh', 'दूध'],
  'dairy': [
    'milk',
    'doodh',
    'dudh',
    'paneer',
    'cheese',
    'butter',
    'ghee',
    'cream',
    'malai',
    'yogurt',
    'buttermilk',
    'chaas',
    'taak',
    'lassi',
    'khoya',
    'khova',
    'mawa',
    'whey',
    'casein',
    'दूध',
    'पनीर',
    'तूप',
    'घी',
    'दही',
  ],
  'gluten': [
    'wheat',
    'atta',
    'maida',
    'gehu',
    'gahu',
    'rava',
    'semolina',
    'barley',
    'rye',
    'bread',
    'pasta',
    'noodle',
    'seitan',
    'couscous',
    'dalia',
    'vermicelli',
    'sevai',
    'shevaya',
    'गेहूं',
    'मैदा',
  ],
  'wheat': ['wheat', 'atta', 'maida', 'gehu', 'gahu', 'rava', 'semolina', 'dalia', 'गेहूं', 'मैदा'],
  'soy': ['soy', 'soya', 'tofu', 'edamame', 'tempeh', 'miso'],
  'egg': ['egg', 'anda', 'ande', 'andi', 'yolk', 'mayonnaise', 'mayo', 'अंडे', 'अंडा', 'अंडी'],
  'fish': [
    'fish',
    'machli',
    'macchi',
    'mase',
    'salmon',
    'tuna',
    'cod',
    'sardine',
    'mackerel',
    'bangda',
    'surmai',
    'pomfret',
    'rohu',
    'hilsa',
    'मछली',
    'मासे',
  ],
  'shellfish': [
    'prawn',
    'shrimp',
    'jhinga',
    'kolambi',
    'crab',
    'lobster',
    'mussel',
    'clam',
    'oyster',
    'scallop',
    'squid',
    'कोळंबी',
  ],
  'prawn': ['prawn', 'shrimp', 'jhinga', 'kolambi', 'कोळंबी'],
  'mustard': ['mustard', 'rai', 'mohari', 'sarson'],
  'eggplant': ['eggplant', 'brinjal', 'baingan', 'vangi', 'vange', 'aubergine', 'वांगी', 'बैंगन'],
  'onion': ['onion', 'shallot', 'spring onion', 'scallion', 'प्याज', 'कांदा'],
  'garlic': ['garlic', 'लहसुन', 'लसूण'],
  'okra': ['okra', 'bhindi', 'bhendi', 'lady finger'],
  'bitter gourd': ['bitter gourd', 'karela', 'karle', 'कारले', 'करेला'],
  'pork': ['pork', 'bacon', 'ham', 'lard', 'prosciutto', 'pepperoni', 'chorizo', 'salami'],
  'beef': ['beef', 'veal'],
};

/// The normalized phrases one avoid entry stands for ("Peanuts" -> peanut, groundnut, moongphali…).
List<List<String>> avoidPhrases(String entry) {
  final key = normalizeName(entry);
  if (key.isEmpty) return const [];
  final singularKey = key.endsWith(' allergy') ? key.substring(0, key.length - 8) : key;
  final group = _avoidGroups[singularKey] ?? _avoidGroups['${singularKey}s'];
  final names = {singularKey, ...?group};
  return [for (final n in names) normalizeName(n).split(' ')];
}

/// Phrases that contain an avoid word but aren't that food.
final _notReally = RegExp(
  r'\b(coconut milk|almond milk|oat milk|soy milk|soya milk|cashew milk|rice milk|peanut butter|'
  r'cocoa butter|vegan (butter|cheese|cream|mayo|mayonnaise)|nutmeg|butternut|egg[- ]?free|eggless|'
  r'dairy[- ]?free|nut[- ]?free|gluten[- ]?free|cream of tartar|water ?chestnut)\b',
  caseSensitive: false,
);

/// The first avoid entry [name] matches, or null. "Peanut oil" matches "peanuts";
/// "eggplant" never matches "egg".
String? avoidHit(String name, Iterable<String> avoid) {
  final tokens = nameTokens(name.replaceAll(_notReally, ' '));
  final full = nameTokens(name);
  for (final entry in avoid) {
    for (final phrase in avoidPhrases(entry)) {
      // A group word may be part of a "not really" phrase ("coconut milk" for "dairy"), but the
      // food named directly still counts ("coconut milk" for "coconut").
      final direct = phrase.join(' ') == normalizeName(entry);
      if (_containsPhrase(direct ? full : tokens, phrase)) return entry.trim();
    }
  }
  return null;
}

// -- diets ------------------------------------------------------------------------------

const _eggWords = {'egg', 'anda', 'ande', 'andi', 'yolk', 'अंडे', 'अंडा', 'अंडी'};

/// Dairy and honey (for vegan), as normalized words or phrases.
const _veganNo = [
  'milk',
  'doodh',
  'dudh',
  'paneer',
  'cheese',
  'butter',
  'ghee',
  'cream',
  'malai',
  'yogurt',
  'buttermilk',
  'chaas',
  'taak',
  'lassi',
  'khoya',
  'khova',
  'mawa',
  'whey',
  'casein',
  'honey',
  'shahad',
  'mayonnaise',
  'mayo',
  'condensed milk',
  'rabri',
  'kulfi',
  'shrikhand',
  'basundi',
  'दूध',
  'पनीर',
  'तूप',
  'घी',
  'दही',
  'मध',
  'शहद',
];

/// Onion, garlic and root vegetables (for Jain).
const _jainNo = [
  'onion',
  'shallot',
  'spring onion',
  'scallion',
  'leek',
  'garlic',
  'ginger',
  'potato',
  'sweet potato',
  'shakarkand',
  'carrot',
  'gajar',
  'beetroot',
  'beet',
  'chukandar',
  'radish',
  'mooli',
  'mula',
  'turnip',
  'shalgam',
  'yam',
  'suran',
  'jimikand',
  'taro',
  'arbi',
  'colocasia',
  'cassava',
  'tapioca',
  'sabudana',
  'kand',
  'ratalu',
  'प्याज',
  'कांदा',
  'लहसुन',
  'लसूण',
  'अदरक',
  'आले',
  'आलू',
  'बटाटा',
  'गाजर',
  'मूली',
];

/// Things that are fine for vegans or Jains even though they contain a "no" word.
final _dietExceptions = RegExp(
  r'\b(coconut (milk|cream)|almond milk|oat milk|soy milk|soya milk|cashew (milk|cream)|rice milk|'
  r'peanut butter|cocoa butter|vegan [a-z]+|plant[- ]based [a-z]+|dairy[- ]?free [a-z]+|cream of tartar|'
  r'dry ginger|ginger powder|sonth|saunth|(garlic|onion|dairy|milk)[- ]?(free|less)|(no|without) (onion|garlic|dairy)( or (onion|garlic))?|'
  r'nutmeg|butternut)\b',
  caseSensitive: false,
);

bool _hasAny(List<String> tokens, List<String> words) =>
    words.any((w) => _containsPhrase(tokens, normalizeName(w).split(' ')));

/// Is [name] an egg ingredient and nothing else non-veg ("2 eggs", "egg yolks")?
bool _eggOnly(String name) {
  final rest = name.toLowerCase().split(_splitter).where((w) => !_eggWords.contains(singular(w))).join(' ');
  return !isNonVegName(rest);
}

/// Why [name] breaks [diet], or null when it doesn't ("chicken: not vegetarian").
String? dietViolation(String name, AskDiet? diet) {
  if (diet == null || diet == AskDiet.nonVeg) return null;
  final nonVeg = isNonVegName(name);
  if (diet == AskDiet.eggetarian) return nonVeg && !_eggOnly(name) ? 'not eggetarian' : null;
  if (nonVeg) return diet == AskDiet.veg ? 'not vegetarian' : 'not ${diet.label.toLowerCase()}';
  final tokens = nameTokens(name.replaceAll(_dietExceptions, ' '));
  if (diet == AskDiet.vegan && _hasAny(tokens, _veganNo)) return 'not vegan';
  if (diet == AskDiet.jain && _hasAny(tokens, _jainNo)) return 'not Jain';
  return null;
}

/// Everything about one ingredient a check should see: the item, its note and the line as written.
String ingredientText(Ingredient i) => [i.item, ?i.note, i.raw].join(' ; ');

/// The first ingredient (or the title) of [r] that breaks [diet]: "chicken (not vegetarian)".
/// The user's own veg/non-veg mark wins for veg and non-veg.
String? recipeDietViolation(Recipe r, AskDiet? diet) {
  if (diet == null || diet == AskDiet.nonVeg) return null;
  final mark = DietMark.fromKey(r.dietMark);
  if (diet == AskDiet.veg && mark == DietMark.veg) return null; // the user says it's veg
  if (mark == DietMark.nonVeg && diet != AskDiet.eggetarian) return 'marked non-veg';
  final items = [for (final g in r.ingredientGroups) ...g.items];
  for (final i in items) {
    final why = dietViolation(ingredientText(i), diet);
    if (why != null) return '${i.item} ($why)';
  }
  // Marked non-veg, but nothing non-veg found: trust the mark.
  if (mark == DietMark.nonVeg && !items.any((i) => isNonVegName(ingredientText(i)))) return 'marked non-veg';
  return dietViolation(r.title, diet) == null ? null : '${r.title} (title)';
}

/// The first avoid hit in [r]'s title or ingredients ("peanut oil (peanuts)"), or null.
String? recipeAvoidHit(Recipe r, Iterable<String> avoid) {
  if (avoid.isEmpty) return null;
  if (avoidHit(r.title, avoid) case final hit?) return '${r.title} ($hit)';
  for (final i in [for (final g in r.ingredientGroups) ...g.items]) {
    if (avoidHit(ingredientText(i), avoid) case final hit?) return '${i.item} ($hit)';
  }
  return null;
}

// -- what you have ----------------------------------------------------------------------

/// Does the recipe ingredient [item] use [have]? Same normalized name, or [have]'s words inside
/// it ("paneer" -> "paneer cubes", "chicken" -> "boneless chicken thigh").
bool usesHave(String item, String have) {
  final h = normalizeName(have);
  if (h.isEmpty) return false;
  final key = normalizeName(item);
  if (key == h) return true;
  return _containsPhrase(nameTokens(item), h.split(' '));
}

/// Is [item] covered by [haves] or the pantry [staples]?
bool isAvailable(String item, Iterable<String> haves, Iterable<String> staples) =>
    isPantryStaple(item, staples) || haves.any((h) => usesHave(item, h));
