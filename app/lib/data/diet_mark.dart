import '../grocery/grocery_names.dart';
import 'recipe.dart';

/// The FSSAI food mark: green circle in a green square (vegetarian) or brown triangle in a brown
/// square (non-vegetarian). Eggs count as non-vegetarian, as on Indian packaging.
enum DietMark {
  veg('veg', 'Vegetarian'),
  nonVeg('nonveg', 'Non-vegetarian');

  const DietMark(this.key, this.label);

  /// Stored in the recipe's `diet_mark` (app-only) when the user picks it.
  final String key;
  final String label;

  static DietMark? fromKey(String? key) => values.where((m) => m.key == key).firstOrNull;
}

/// Words (normalized, singular) that make a dish non-vegetarian. Eggs included (FSSAI).
const _nonVegWords = {
  // meat and poultry
  'chicken', 'mutton', 'lamb', 'goat', 'beef', 'veal', 'pork', 'bacon', 'ham', 'sausage', 'salami',
  'pepperoni', 'prosciutto', 'chorizo', 'meat', 'mince', 'keema', 'kheema', 'turkey', 'duck', 'venison',
  'liver', 'gosht', 'murgh', 'murg', 'kombdi', 'lard', 'gelatin', 'gelatine', 'bone',
  // fish and seafood
  'fish', 'salmon', 'tuna', 'cod', 'sardine', 'mackerel', 'anchovy', 'tilapia', 'basa', 'hilsa', 'rohu',
  'surmai', 'pomfret', 'bangda', 'rawas', 'bombil', 'prawn', 'shrimp', 'kolambi', 'jhinga', 'crab',
  'lobster', 'squid', 'calamari', 'octopus', 'oyster', 'mussel', 'clam', 'scallop', 'machli', 'macchi',
  'mase',
  // eggs
  'egg', 'anda', 'ande', 'andi', 'yolk', 'अंडे', 'अंडा', 'अंडी', 'चिकन', 'मटण', 'मटन', 'मासे', 'मछली', 'कोळंबी',
};

/// Phrases that look non-veg but aren't, checked before the words ("eggless", "egg replacer").
final _vegPhrases = RegExp(
  r'\b(eggless|egg[- ]?free|egg replacer|flax egg|chia egg|vegan egg|no egg|without egg|'
  r'veg(etable)? stock|kidney bean|eggplant|mock (chicken|meat)|soy (chunk|chicken|keema)|'
  r'jackfruit|chicken masala|oyster mushroom)(e?s)?\b',
  caseSensitive: false,
);

/// Whether one ingredient makes a dish non-vegetarian.
bool isNonVegIngredient(Ingredient i) => isNonVegName('${i.item} ${i.note ?? ''}');

/// Whether an ingredient name ("Chicken thighs", "eggless mayo") is non-vegetarian.
bool isNonVegName(String name) {
  final text = name.replaceAll(_vegPhrases, ' ');
  final words = normalizeName(text).split(' ');
  for (var n = 0; n < words.length; n++) {
    if (_nonVegWords.contains(words[n])) return true;
    if (n + 1 < words.length && _nonVegWords.contains('${words[n]} ${words[n + 1]}')) return true;
  }
  return false;
}

/// The mark guessed from the ingredients: non-veg if any is, veg otherwise. Null when the
/// recipe has no ingredients (nothing to go on).
DietMark? inferDietMark(Recipe r) {
  final items = [for (final g in r.ingredientGroups) ...g.items];
  if (items.isEmpty) return null;
  return items.any(isNonVegIngredient) ? DietMark.nonVeg : DietMark.veg;
}

/// The guess from ingredient names only (the home list's cards).
DietMark? inferDietMarkFromNames(Iterable<String> names) {
  if (names.isEmpty) return null;
  return names.any(isNonVegName) ? DietMark.nonVeg : DietMark.veg;
}

/// What the recipe shows: the user's choice, else the guess.
DietMark? dietMarkFor(Recipe r) => DietMark.fromKey(r.dietMark) ?? inferDietMark(r);
