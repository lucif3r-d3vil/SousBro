import 'aisles.dart';
import 'grocery_names.dart';

/// What to show next to an ingredient: an emoji when we're sure what it is, else its aisle.
sealed class IngredientIcon {
  const IngredientIcon();
}

class EmojiIcon extends IngredientIcon {
  const EmojiIcon(this.emoji, {this.custom = false});
  final String emoji;

  /// The user picked it (long-press).
  final bool custom;

  @override
  bool operator ==(Object other) => other is EmojiIcon && other.emoji == emoji && other.custom == custom;
  @override
  int get hashCode => Object.hash(emoji, custom);
  @override
  String toString() => 'EmojiIcon($emoji)';
}

class AisleIcon extends IngredientIcon {
  const AisleIcon(this.aisle);
  final Aisle aisle;

  @override
  bool operator ==(Object other) => other is AisleIcon && other.aisle == aisle;
  @override
  int get hashCode => aisle.hashCode;
  @override
  String toString() => 'AisleIcon(${aisle.name})';
}

/// Several words that name one thing, matched before single words, so "coconut milk" is a
/// coconut and "peanut butter" a peanut, never milk or butter. Keys are normalized names.
const _phraseEmoji = {
  'garlic clove': '🧄',
  'coconut milk': '🥥',
  'coconut cream': '🥥',
  'coconut water': '🥥',
  'desiccated coconut': '🥥',
  'peanut butter': '🥜',
  'olive oil': '🫒',
  'sweet potato': '🍠',
  'bell pepper': '🫑',
  'shimla mirch': '🫑',
  'green chilli': '🌶️',
  'red chilli': '🌶️',
  'dry red chilli': '🌶️',
  'kashmiri chilli': '🌶️',
  'lemon juice': '🍋',
  'lime juice': '🍋',
  'lemon zest': '🍋',
  'tomato puree': '🍅',
  'tomato paste': '🍅',
  'spring onion': '🧅',
  'green onion': '🧅',
  'curry leaf': '🌿',
  'coriander leaf': '🌿',
  'mint leaf': '🌿',
  'methi leaf': '🌿',
  'fenugreek leaf': '🌿',
  'kasuri methi': '🌿',
  'bay leaf': '🍃',
  'tej patta': '🍃',
  'egg white': '🥚',
  'egg yolk': '🥚',
  'sweet corn': '🌽',
  'corn kernel': '🌽',
  'green pea': '🫛',
  'chicken breast': '🍗',
  'chicken thigh': '🍗',
  'wheat flour': '🌾',
  'rice flour': '🌾',
  'tea leaf': '🍵',
  'chai patti': '🍵',
  'kala namak': '🧂',
  'sendha namak': '🧂',
  'rock salt': '🧂',
  'black salt': '🧂',
  'sea salt': '🧂',
};

/// The item's last word (its head noun) decides: "red onion" is an onion, while "garlic powder"
/// ends in "powder", which isn't here, so it falls back to the spice aisle instead of 🧄.
const _wordEmoji = {
  // aromatics
  'onion': '🧅', 'shallot': '🧅', 'pyaz': '🧅', 'kanda': '🧅', 'कांदा': '🧅', 'प्याज': '🧅',
  'tomato': '🍅', 'tamatar': '🍅', 'टोमॅटो': '🍅', 'टमाटर': '🍅',
  'garlic': '🧄', 'lasun': '🧄', 'lehsun': '🧄', 'लसूण': '🧄', 'लहसुन': '🧄',
  'ginger': '🫚', 'adrak': '🫚', 'aale': '🫚', 'आले': '🫚', 'अदरक': '🫚',
  'chilli': '🌶️', 'chili': '🌶️', 'chile': '🌶️', 'mirchi': '🌶️', 'mirch': '🌶️', 'मिरची': '🌶️', 'मिर्च': '🌶️',
  'jalapeno': '🌶️',
  'capsicum': '🫑',
  // dairy
  'milk': '🥛', 'doodh': '🥛', 'dudh': '🥛', 'buttermilk': '🥛', 'chaas': '🥛', 'taak': '🥛', 'दूध': '🥛',
  'butter': '🧈', 'ghee': '🧈', 'makhan': '🧈', 'toop': '🧈', 'तूप': '🧈', 'घी': '🧈', 'लोणी': '🧈',
  'cheese': '🧀', 'paneer': '🧀', 'mozzarella': '🧀', 'cheddar': '🧀', 'parmesan': '🧀', 'पनीर': '🧀',
  'egg': '🥚', 'anda': '🥚', 'अंडी': '🥚', 'अंडे': '🥚', 'अंडा': '🥚',
  // grains, dals, flours
  'rice': '🍚', 'chawal': '🍚', 'tandul': '🍚', 'basmati': '🍚', 'poha': '🍚', 'तांदूळ': '🍚', 'चावल': '🍚',
  'dal': '🫘', 'daal': '🫘', 'bean': '🫘', 'rajma': '🫘', 'chana': '🫘', 'chickpea': '🫘', 'chole': '🫘',
  'lentil': '🫘', 'moong': '🫘', 'masoor': '🫘', 'urad': '🫘', 'toor': '🫘', 'matki': '🫘', 'डाळ': '🫘',
  'दाल': '🫘',
  'flour': '🌾', 'atta': '🌾', 'maida': '🌾', 'besan': '🌾', 'rava': '🌾', 'oat': '🌾', 'wheat': '🌾',
  'jowar': '🌾', 'bajra': '🌾', 'bajri': '🌾', 'ragi': '🌾', 'nachni': '🌾', 'बेसन': '🌾', 'रवा': '🌾',
  'pasta': '🍝', 'spaghetti': '🍝', 'macaroni': '🍝', 'penne': '🍝', 'noodle': '🍜', 'ramen': '🍜',
  'bread': '🍞', 'pav': '🍞', 'bun': '🍞', 'toast': '🍞',
  'roti': '🫓', 'chapati': '🫓', 'naan': '🫓', 'paratha': '🫓', 'tortilla': '🫓', 'pita': '🫓',
  // vegetables
  'potato': '🥔', 'aloo': '🥔', 'batata': '🥔', 'बटाटा': '🥔', 'आलू': '🥔',
  'carrot': '🥕', 'gajar': '🥕',
  'cucumber': '🥒', 'kakdi': '🥒', 'kheera': '🥒', 'zucchini': '🥒',
  'brinjal': '🍆', 'eggplant': '🍆', 'aubergine': '🍆', 'baingan': '🍆', 'vangi': '🍆', 'वांगी': '🍆',
  'broccoli': '🥦',
  'corn': '🌽', 'makai': '🌽', 'bhutta': '🌽',
  'mushroom': '🍄',
  'pea': '🫛', 'matar': '🫛', 'vatana': '🫛', 'मटार': '🫛',
  'spinach': '🥬', 'palak': '🥬', 'cabbage': '🥬', 'lettuce': '🥬', 'kale': '🥬', 'पालक': '🥬',
  'coriander': '🌿', 'kothimbir': '🌿', 'cilantro': '🌿', 'mint': '🌿', 'pudina': '🌿', 'methi': '🌿',
  'fenugreek': '🌿', 'basil': '🌿', 'parsley': '🌿', 'dill': '🌿', 'shepu': '🌿', 'kadipatta': '🌿',
  'kadhipatta': '🌿', 'कोथिंबीर': '🌿', 'पुदिना': '🌿', 'मेथी': '🌿',
  'avocado': '🥑', 'olive': '🫒',
  // fruit
  'lemon': '🍋', 'lime': '🍋', 'nimbu': '🍋', 'limbu': '🍋', 'लिंबू': '🍋', 'नींबू': '🍋',
  'apple': '🍎', 'banana': '🍌', 'kela': '🍌', 'keli': '🍌', 'mango': '🥭', 'aam': '🥭', 'amba': '🥭',
  'pineapple': '🍍', 'strawberry': '🍓', 'grape': '🍇', 'orange': '🍊', 'santra': '🍊', 'watermelon': '🍉',
  'pear': '🍐', 'peach': '🍑', 'cherry': '🍒', 'blueberry': '🫐', 'kiwi': '🥝', 'melon': '🍈',
  'coconut': '🥥', 'nariyal': '🥥', 'naral': '🥥', 'khobra': '🥥', 'नारळ': '🥥',
  'peanut': '🥜', 'groundnut': '🥜', 'shengdana': '🥜', 'moongphali': '🥜', 'शेंगदाणे': '🥜',
  // meat, fish
  'chicken': '🍗', 'murgh': '🍗', 'kombdi': '🍗', 'चिकन': '🍗',
  'mutton': '🥩', 'lamb': '🥩', 'beef': '🥩', 'pork': '🥩', 'meat': '🥩', 'keema': '🥩', 'gosht': '🥩',
  'bacon': '🥓',
  'fish': '🐟', 'salmon': '🐟', 'tuna': '🐟', 'surmai': '🐟', 'pomfret': '🐟', 'bangda': '🐟', 'rawas': '🐟',
  'machli': '🐟', 'मासे': '🐟',
  'prawn': '🦐', 'shrimp': '🦐', 'kolambi': '🦐', 'jhinga': '🦐', 'कोळंबी': '🦐',
  'crab': '🦀', 'squid': '🦑', 'lobster': '🦞', 'oyster': '🦪',
  // pantry
  'salt': '🧂', 'namak': '🧂', 'meeth': '🧂', 'मीठ': '🧂', 'नमक': '🧂',
  'honey': '🍯', 'shahad': '🍯', 'मध': '🍯',
  'water': '💧', 'pani': '💧', 'पाणी': '💧', 'पानी': '💧',
  'ice': '🧊',
  'chocolate': '🍫', 'cocoa': '🍫',
  'coffee': '☕', 'tea': '🍵', 'chai': '🍵',
  'wine': '🍷', 'beer': '🍺',
};

/// Spices and other items the user expects us to know (jeera, haldi, hing…) that have no honest
/// emoji: always their aisle, whatever the aisle rules say.
const _knownAisle = {
  'jeera': Aisle.spicesMasalas,
  'haldi': Aisle.spicesMasalas,
  'asafoetida': Aisle.spicesMasalas,
  'mustard seed': Aisle.spicesMasalas,
  'garam masala': Aisle.spicesMasalas,
  'hing': Aisle.spicesMasalas,
  'ajwain': Aisle.spicesMasalas,
  'saunf': Aisle.spicesMasalas,
  'elaichi': Aisle.spicesMasalas,
  'cardamom': Aisle.spicesMasalas,
  'clove': Aisle.spicesMasalas,
  'cinnamon': Aisle.spicesMasalas,
  'dalchini': Aisle.spicesMasalas,
  'jaggery': Aisle.oilsCondiments,
  'gul': Aisle.oilsCondiments,
  'gur': Aisle.oilsCondiments,
  'sugar': Aisle.oilsCondiments,
  'oil': Aisle.oilsCondiments,
  'tamarind': Aisle.oilsCondiments,
  'rose water': Aisle.oilsCondiments,
  'kewra water': Aisle.oilsCondiments,
  'chinch': Aisle.oilsCondiments,
};

/// The emoji for [name], or null when we don't know it for sure.
String? emojiFor(String name) {
  final key = normalizeName(name);
  if (_phraseEmoji[key] ?? _wordEmoji[key] case final e?) return e;
  if (_knownAisle.containsKey(key)) return null;
  final words = key.split(' ');
  // The longest trailing phrase first ("dry red chilli" before "chilli").
  for (var start = 0; start < words.length - 1; start++) {
    if (_phraseEmoji[words.sublist(start).join(' ')] case final e?) return e;
  }
  final head = words.last;
  // "masoor dal", "kidney bean": the head noun. Prep and form words ("powder", "paste",
  // "seed", "oil", "stock"…) aren't in the map, so those fall back to the aisle.
  return _wordEmoji[head];
}

/// The icon for [name]: the user's choice ([overrides], by normalized name), then a sure emoji,
/// then the aisle. Never a guess.
IngredientIcon ingredientIcon(
  String name, {
  Map<String, String> overrides = const {},
  Map<String, Aisle> aisleOverrides = const {},
}) {
  final key = normalizeName(name);
  if (overrides[key] case final e?) return EmojiIcon(e, custom: true);
  if (emojiFor(name) case final e?) return EmojiIcon(e);
  return AisleIcon(_knownAisle[key] ?? aisleFor(name, overrides: aisleOverrides));
}

/// Items too common to stand for a dish ("onion" isn't what a curry is about).
const _supporting = {
  '🧅', '🍅', '🧄', '🫚', '🌶️', '🧂', '💧', '🧊', '🍋', '🌿', '🍃', '🧈', '🥛', '🍯',
};

/// The emoji that best stands for a dish (placeholder art): a sure emoji in its title first
/// ("Aloo gobi" -> 🥔), then the first main ingredient, then any ingredient, else null.
String? mainEmoji(String title, Iterable<String> ingredientNames) {
  final words = normalizeName(title).split(' ');
  for (var i = 0; i < words.length; i++) {
    if (i + 1 < words.length) {
      if (_phraseEmoji['${words[i]} ${words[i + 1]}'] case final e?) return e;
    }
    if (_wordEmoji[words[i]] case final e? when !_supporting.contains(e)) return e;
  }
  String? fallback;
  for (final n in ingredientNames) {
    final e = emojiFor(n);
    if (e == null) continue;
    if (!_supporting.contains(e)) return e;
    fallback ??= e;
  }
  return fallback;
}
