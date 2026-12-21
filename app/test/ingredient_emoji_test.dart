import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/grocery/aisles.dart';
import 'package:sousbro/grocery/ingredient_emoji.dart';

void main() {
  group('emojiFor', () {
    test('common English names, plurals and prep words', () {
      expect(emojiFor('Onions, finely chopped'), '🧅');
      expect(emojiFor('2 ripe tomatoes'.replaceFirst('2 ', '')), '🍅');
      expect(emojiFor('garlic cloves'), '🧄');
      expect(emojiFor('green chillies'), '🌶️');
      expect(emojiFor('milk'), '🥛');
      expect(emojiFor('butter'), '🧈');
      expect(emojiFor('ghee'), '🧈');
      expect(emojiFor('basmati rice'), '🍚');
      expect(emojiFor('toor dal'), '🫘');
      expect(emojiFor('kidney beans'), '🫘');
      expect(emojiFor('potatoes'), '🥔');
      expect(emojiFor('lemon'), '🍋');
      expect(emojiFor('salt'), '🧂');
      expect(emojiFor('fresh ginger'), '🫚');
      expect(emojiFor('red onion'), '🧅');
    });

    test('Hindi and Marathi names (Latin script)', () {
      expect(emojiFor('kanda'), '🧅');
      expect(emojiFor('pyaz'), '🧅');
      expect(emojiFor('lasun'), '🧄');
      expect(emojiFor('adrak'), '🫚');
      expect(emojiFor('aloo'), '🥔');
      expect(emojiFor('batata'), '🥔');
      expect(emojiFor('besan'), '🌾');
      expect(emojiFor('gram flour'), '🌾');
      expect(emojiFor('rava'), '🌾');
      expect(emojiFor('sooji'), '🌾');
      expect(emojiFor('paneer'), '🧀');
      expect(emojiFor('cottage cheese'), '🧀');
      expect(emojiFor('kothimbir'), '🌿');
      expect(emojiFor('kadipatta'), '🌿');
      expect(emojiFor('curry leaves'), '🌿');
      expect(emojiFor('methi'), '🌿');
      expect(emojiFor('kasuri methi'), '🌿');
      expect(emojiFor('dahi'), isNull, reason: 'no honest yogurt emoji: the dairy aisle instead');
    });

    test('Devanagari names', () {
      expect(emojiFor('कांदा'), '🧅');
      expect(emojiFor('लसूण'), '🧄');
      expect(emojiFor('बटाटा'), '🥔');
      expect(emojiFor('पनीर'), '🧀');
      expect(emojiFor('कोथिंबीर'), '🌿');
    });

    test('never a wrong emoji: phrases win, forms of an item fall back', () {
      expect(emojiFor('coconut milk'), '🥥', reason: 'not milk');
      expect(emojiFor('peanut butter'), '🥜', reason: 'not butter');
      expect(emojiFor('sweet potato'), '🍠');
      expect(emojiFor('bell pepper'), '🫑');
      expect(emojiFor('eggplant'), '🍆', reason: 'not egg');
      expect(emojiFor('garlic powder'), isNull);
      expect(emojiFor('ginger garlic paste'), isNull);
      expect(emojiFor('coconut oil'), isNull);
      expect(emojiFor('red chilli powder'), isNull);
      expect(emojiFor('chicken stock'), isNull);
      expect(emojiFor('rose water'), isNull);
      expect(emojiFor('lemongrass'), isNull);
    });
  });

  group('ingredientIcon', () {
    test('falls back to the aisle, never a guess', () {
      expect(ingredientIcon('jeera'), const AisleIcon(Aisle.spicesMasalas));
      expect(ingredientIcon('cumin seeds'), const AisleIcon(Aisle.spicesMasalas));
      expect(ingredientIcon('haldi'), const AisleIcon(Aisle.spicesMasalas));
      expect(ingredientIcon('turmeric powder'), const AisleIcon(Aisle.spicesMasalas));
      expect(ingredientIcon('hing'), const AisleIcon(Aisle.spicesMasalas));
      expect(ingredientIcon('garlic powder'), const AisleIcon(Aisle.spicesMasalas));
      expect(ingredientIcon('coconut oil'), const AisleIcon(Aisle.oilsCondiments));
      expect(ingredientIcon('dahi'), const AisleIcon(Aisle.dairy));
      expect(ingredientIcon('something odd'), const AisleIcon(Aisle.other));
    });

    test("the user's choice wins, for every spelling of the same item", () {
      const o = {'jeera': '🟤', 'onion': '🫠'};
      expect(ingredientIcon('cumin seeds', overrides: o), const EmojiIcon('🟤', custom: true));
      expect(ingredientIcon('Onions, sliced', overrides: o), const EmojiIcon('🫠', custom: true));
      expect(ingredientIcon('tomato', overrides: o), const EmojiIcon('🍅'));
    });

    test('aisle choices are used for the fallback', () {
      expect(
        ingredientIcon('matki sprouts', aisleOverrides: {'matki sprout': Aisle.grainsDals}),
        const AisleIcon(Aisle.grainsDals),
      );
    });
  });

  group('mainEmoji (placeholder art)', () {
    test("the title's main item first", () {
      expect(mainEmoji('Aloo gobi', ['oil', 'onion', 'potato']), '🥔');
      expect(mainEmoji('Butter chicken', ['butter', 'chicken']), '🍗');
      expect(mainEmoji('Paneer butter masala', ['butter', 'paneer']), '🧀');
    });

    test('then the first main ingredient, skipping onion, salt and friends', () {
      expect(mainEmoji('Weeknight curry', ['oil', 'onion', 'tomato', 'toor dal', 'salt']), '🫘');
      expect(mainEmoji('Tadka', ['onion', 'garlic']), '🧅');
      expect(mainEmoji('Mystery', ['jeera', 'hing']), isNull);
    });
  });
}
