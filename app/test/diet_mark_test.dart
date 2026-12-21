import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/data/diet_mark.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/ui/diet_mark_badge.dart';

Recipe _r(List<String> items, {String? mark}) => Recipe(
  id: 'r',
  title: 'Dish',
  ingredientGroups: [
    IngredientGroup(
      items: [for (final i in items) Ingredient(raw: i, item: i)],
    ),
  ],
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
  dietMark: mark,
);

void main() {
  group('inferDietMark', () {
    test('vegetarian when nothing is meat, fish or egg', () {
      expect(inferDietMark(_r(['paneer', 'butter', 'tomatoes', 'kasuri methi'])), DietMark.veg);
      expect(inferDietMark(_r(['toor dal', 'jeera', 'hing'])), DietMark.veg);
    });

    test('meat, fish and seafood are non-vegetarian', () {
      expect(inferDietMark(_r(['onion', 'chicken thighs'])), DietMark.nonVeg);
      expect(inferDietMark(_r(['mutton', 'curd'])), DietMark.nonVeg);
      expect(inferDietMark(_r(['prawns'])), DietMark.nonVeg);
      expect(inferDietMark(_r(['surmai steaks'])), DietMark.nonVeg);
      expect(inferDietMark(_r(['fish sauce'])), DietMark.nonVeg);
      expect(inferDietMark(_r(['gelatine'])), DietMark.nonVeg);
    });

    test('eggs count as non-vegetarian (FSSAI)', () {
      expect(inferDietMark(_r(['flour', '2 eggs'.substring(2)])), DietMark.nonVeg);
      expect(inferDietMark(_r(['egg yolk'])), DietMark.nonVeg);
      expect(inferDietMark(_r(['anda'])), DietMark.nonVeg);
    });

    test('Hindi and Marathi names', () {
      expect(inferDietMark(_r(['kombdi'])), DietMark.nonVeg);
      expect(inferDietMark(_r(['kolambi'])), DietMark.nonVeg);
      expect(inferDietMark(_r(['murgh'])), DietMark.nonVeg);
      expect(inferDietMark(_r(['अंडी'])), DietMark.nonVeg);
      expect(inferDietMark(_r(['चिकन'])), DietMark.nonVeg);
      expect(inferDietMark(_r(['कांदा', 'बटाटा'])), DietMark.veg);
    });

    test('look-alikes stay vegetarian', () {
      expect(inferDietMark(_r(['eggplant'])), DietMark.veg);
      expect(inferDietMark(_r(['eggless mayonnaise'])), DietMark.veg);
      expect(inferDietMark(_r(['flax egg'])), DietMark.veg);
      expect(inferDietMark(_r(['oyster mushrooms'])), DietMark.veg);
      expect(inferDietMark(_r(['vegetable stock'])), DietMark.veg);
      expect(inferDietMark(_r(['kidney beans'])), DietMark.veg);
      expect(inferDietMark(_r(['soy chunks'])), DietMark.veg);
      expect(inferDietMark(_r(['garam masala'])), DietMark.veg);
    });

    test('no ingredients: no mark', () {
      expect(inferDietMark(_r([])), isNull);
      expect(inferDietMarkFromNames(const []), isNull);
    });

    test("the user's choice wins over the guess", () {
      expect(dietMarkFor(_r(['chicken'], mark: 'veg')), DietMark.veg);
      expect(dietMarkFor(_r(['paneer'], mark: 'nonveg')), DietMark.nonVeg);
      expect(dietMarkFor(_r(['paneer'], mark: 'bogus')), DietMark.veg);
    });
  });

  testWidgets('the badge is labelled for screen readers', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          children: [
            DietMarkBadge(mark: DietMark.veg),
            DietMarkBadge(mark: DietMark.nonVeg),
          ],
        ),
      ),
    );
    expect(find.bySemanticsLabel('Vegetarian'), findsOneWidget);
    expect(find.bySemanticsLabel('Non-vegetarian'), findsOneWidget);
    handle.dispose();
  });
}
