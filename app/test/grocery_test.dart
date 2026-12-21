import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/grocery/aisles.dart';
import 'package:sousbro/grocery/grocery_list.dart';
import 'package:sousbro/grocery/grocery_names.dart';
import 'package:sousbro/import/ingredients.dart';
import 'package:sousbro/plan/meal_plan.dart';

final _at = DateTime.utc(2026, 12, 1);

/// A synthetic recipe whose ingredient lines go through the real parser.
Recipe recipe(String id, List<String> lines, {double? servings}) => Recipe(
  id: id,
  title: 'Recipe $id',
  servings: servings,
  ingredientGroups: [
    IngredientGroup(items: [for (final l in lines) parseIngredient(l)]),
  ],
  createdAt: _at,
  updatedAt: _at,
);

GroceryItem item(List<GroceryItem> list, String key) => list.firstWhere((i) => i.key == key);

void main() {
  group('names', () {
    test('case, plural and prep words do not matter', () {
      expect(normalizeName('Tomatoes, finely chopped'), 'tomato');
      expect(normalizeName('tomato'), 'tomato');
      expect(normalizeName('Green Chillies (slit)'), 'green chilli');
      expect(normalizeName('green chilies'), 'green chilli');
      expect(normalizeName('2 large Onions'), '2 onion');
      expect(normalizeName('Salt to taste'), 'salt');
      expect(normalizeName('Curry leaves'), 'curry leaf');
      expect(normalizeName('berries'), 'berry');
    });

    test('Hindi/Marathi names fold into one item', () {
      expect(normalizeName('Kothimbir'), 'coriander leaf');
      expect(normalizeName('fresh cilantro'), 'coriander leaf');
      expect(normalizeName('coriander leaves'), 'coriander leaf');
      expect(normalizeName('Cumin seeds'), 'jeera');
      expect(normalizeName('turmeric powder'), 'haldi');
      expect(normalizeName('Gram flour'), 'besan');
      expect(normalizeName('sooji'), 'rava');
      expect(normalizeName('tuvar dal'), 'toor dal');
    });

    test('display name keeps the words but drops notes', () {
      expect(displayName('onions, sliced'), 'Onions');
      expect(displayName('paneer (cubed)'), 'Paneer');
    });
  });

  group('aisles', () {
    Aisle a(String n) => aisleFor(n);
    test('English items', () {
      expect(a('Red onion'), Aisle.vegetablesFruit);
      expect(a('Whole milk'), Aisle.dairy);
      expect(a('Basmati rice'), Aisle.grainsDals);
      expect(a('Garam masala'), Aisle.spicesMasalas);
      expect(a('Coconut oil'), Aisle.oilsCondiments);
      expect(a('Garlic powder'), Aisle.spicesMasalas);
      expect(a('Chicken thighs'), Aisle.meatFish);
      expect(a('Pav'), Aisle.bakery);
      expect(a('Pav bhaji masala'), Aisle.spicesMasalas);
      expect(a('Baking soda'), Aisle.other);
      expect(a('Aluminium foil'), Aisle.other);
    });

    test('Hindi and Marathi names', () {
      expect(a('jeera'), Aisle.spicesMasalas);
      expect(a('haldi'), Aisle.spicesMasalas);
      expect(a('besan'), Aisle.grainsDals);
      expect(a('rava'), Aisle.grainsDals);
      expect(a('toor dal'), Aisle.grainsDals);
      expect(a('paneer'), Aisle.dairy);
      expect(a('kothimbir'), Aisle.vegetablesFruit);
      expect(a('kadhipatta'), Aisle.vegetablesFruit);
      expect(a('hing'), Aisle.spicesMasalas);
      expect(a('kanda'), Aisle.vegetablesFruit);
      expect(a('शेंगदाणे'), Aisle.other, reason: 'unknown words stay in Other');
      expect(a('हळद'), Aisle.spicesMasalas);
      expect(a('कोथिंबीर'), Aisle.vegetablesFruit);
      expect(a('बेसन'), Aisle.grainsDals);
    });

    test("the user's choice wins", () {
      expect(aisleFor('Coconut', overrides: {'coconut': Aisle.other}), Aisle.other);
      expect(aisleFor('Coconuts', overrides: {'coconut': Aisle.other}), Aisle.other);
    });
  });

  group('pantry staples', () {
    test('default staples and generic variants are left out', () {
      for (final n in [
        'Salt',
        'salt to taste',
        'Water',
        'warm water',
        'Sugar',
        'oil',
        'vegetable oil',
        'Cooking oil',
      ]) {
        expect(isPantryStaple(n, defaultPantryStaples), isTrue, reason: n);
      }
      for (final n in ['Sesame oil', 'brown sugar', 'black salt', 'coconut water', 'olive oil']) {
        expect(isPantryStaple(n, defaultPantryStaples), isFalse, reason: n);
      }
    });

    test('generated lists skip them; an edited list is respected', () {
      final r = recipe('a', ['1 tsp salt', '2 tbsp oil', '1 cup water', '200 g paneer', '1 tsp sugar']);
      expect(buildGroceryList([GroceryInput(r)]).map((i) => i.key), ['paneer']);
      final edited = buildGroceryList([GroceryInput(r)], pantry: ['salt', 'paneer']);
      expect(edited.map((i) => i.key).toSet(), {'oil', 'water', 'sugar'});
    });
  });

  group('merging and unit math', () {
    test('same unit adds up; case and plural do not matter', () {
      final list = buildGroceryList([
        GroceryInput(recipe('a', ['2 Tomatoes', '200 g paneer'])),
        GroceryInput(recipe('b', ['1 tomato, chopped', '300 g Paneer'])),
      ]);
      expect(item(list, 'tomato').amount, '3');
      expect(item(list, 'paneer').amount, '500 g');
      expect(item(list, 'paneer').sources.map((s) => s.recipeId), ['a', 'b']);
    });

    test('g + kg and ml + l convert', () {
      final list = buildGroceryList([
        GroceryInput(recipe('a', ['500 g potatoes', '750 ml milk'])),
        GroceryInput(recipe('b', ['1 kg potatoes', '0.5 l milk'])),
      ]);
      expect(item(list, 'potato').amount, '1½ kg');
      expect(item(list, 'milk').amount, '1.3 l');
    });

    test('tsp, tbsp and cup convert', () {
      final list = buildGroceryList([
        GroceryInput(recipe('a', ['1 tbsp ghee', '1 tsp jeera', '½ cup besan'])),
        GroceryInput(recipe('b', ['1 tbsp ghee', '2 tsp cumin seeds', '4 tbsp besan'])),
      ]);
      expect(item(list, 'ghee').amount, '2 tbsp');
      expect(item(list, 'jeera').amount, '1 tbsp');
      expect(item(list, 'besan').amount, '¾ cup');
    });

    test('units that do not convert are listed together', () {
      final list = buildGroceryList([
        GroceryInput(recipe('a', ['200 g rava'])),
        GroceryInput(recipe('b', ['1 cup sooji'])),
      ]);
      expect(item(list, 'rava').amount, '200 g + 1 cup');
      expect(item(list, 'rava').sources.length, 2);
    });

    test('ranges add both ends', () {
      final list = buildGroceryList([
        GroceryInput(recipe('a', ['2-3 cloves garlic'])),
        GroceryInput(recipe('b', ['2 cloves garlic'])),
      ]);
      expect(item(list, 'garlic').amount, '4–5 clove');
    });

    test('"to taste" items appear once without an amount', () {
      final list = buildGroceryList([
        GroceryInput(recipe('a', ['Black pepper to taste'])),
        GroceryInput(recipe('b', ['black pepper, to taste'])),
      ]);
      final pepper = list.where((i) => i.key == 'black pepper').toList();
      expect(pepper, hasLength(1));
      expect(pepper.single.amount, isNull);
      expect(pepper.single.aisle, Aisle.spicesMasalas);
    });

    test('sorted by aisle, then name', () {
      final list = buildGroceryList([
        GroceryInput(recipe('a', ['200 g paneer', '1 onion', '1 cup rice', '1 tsp haldi', '2 garlic cloves'])),
      ]);
      expect(list.map((i) => i.aisle).toList(), [
        Aisle.vegetablesFruit,
        Aisle.vegetablesFruit,
        Aisle.dairy,
        Aisle.grainsDals,
        Aisle.spicesMasalas,
      ]);
      expect(list.first.name, 'Garlic');
    });
  });

  group('servings scaling', () {
    test('entry factor: servings over the recipe, else a multiplier', () {
      expect(entryFactor(recipeServings: 4, servings: 6), 1.5);
      expect(entryFactor(recipeServings: 4, servings: null), 1);
      expect(entryFactor(recipeServings: null, servings: 2), 2);
      expect(entryFactor(recipeServings: 4, servings: 0), 1);
    });

    test('each entry scales its own recipe into the list', () {
      final dal = recipe('a', ['1 cup toor dal', '2 tomatoes', 'Salt to taste'], servings: 4);
      final list = buildGroceryList([
        GroceryInput(dal, factor: entryFactor(recipeServings: 4, servings: 8)), // dinner for 8
        GroceryInput(dal, factor: entryFactor(recipeServings: 4, servings: 2)), // lunch for 2
      ]);
      expect(item(list, 'toor dal').amount, '2½ cup');
      expect(item(list, 'tomato').amount, '5');
      expect(item(list, 'toor dal').sources, hasLength(1), reason: 'one source per recipe');
    });
  });

  group('regenerating keeps ticks', () {
    GroceryItem gi(String key, Aisle aisle, {bool checked = false, bool manual = false}) =>
        GroceryItem(id: key, key: key, name: key, aisle: aisle, checked: checked, manual: manual);

    test('same name and aisle stays ticked; others start unticked', () {
      final old = [
        gi('onion', Aisle.vegetablesFruit, checked: true),
        gi('paneer', Aisle.dairy, checked: true),
        gi('rice', Aisle.grainsDals),
        gi('milk', Aisle.dairy, checked: true, manual: true),
      ];
      final fresh = [
        gi('onion', Aisle.vegetablesFruit),
        gi('paneer', Aisle.other), // moved aisle: a different line now
        gi('rice', Aisle.grainsDals),
        gi('milk', Aisle.dairy), // a manual tick does not carry over to a generated item
        gi('tomato', Aisle.vegetablesFruit),
      ];
      final out = {for (final i in carryTicks(fresh, old)) i.key: i.checked};
      expect(out, {'onion': true, 'paneer': false, 'rice': false, 'milk': false, 'tomato': false});
    });
  });

  test('share text: items to buy by aisle, plain text', () {
    final items = [
      const GroceryItem(id: '1', key: 'paneer', name: 'Paneer', aisle: Aisle.dairy, amount: '500 g'),
      const GroceryItem(id: '2', key: 'onion', name: 'Onion', aisle: Aisle.vegetablesFruit, amount: '3'),
      const GroceryItem(id: '3', key: 'coriander leaf', name: 'Kothimbir', aisle: Aisle.vegetablesFruit),
      const GroceryItem(id: '4', key: 'rice', name: 'Rice', aisle: Aisle.grainsDals, checked: true),
    ];
    expect(
      shareText(items),
      'Grocery list\n'
      '\n'
      'Vegetables & fruit\n'
      '• Kothimbir\n'
      '• Onion — 3\n'
      '\n'
      'Dairy\n'
      '• Paneer — 500 g',
    );
    expect(shareText([items.last]), 'Grocery list\n\nNothing left to buy.');
  });
}
