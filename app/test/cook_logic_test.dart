import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/cook/cook_view.dart';
import 'package:sousbro/cook/scale.dart';
import 'package:sousbro/cook/timer_parse.dart';
import 'package:sousbro/cook/units.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/ui/format.dart';

Ingredient ing(String raw, {double? q, double? max, String? unit, String? item, String? note}) =>
    Ingredient(raw: raw, quantity: q, quantityMax: max, unit: unit, item: item ?? raw, note: note);

void main() {
  group('timer parsing', () {
    List<(int, int?, String)> parse(String s) => [for (final t in parseTimers(s)) (t.seconds, t.maxSeconds, t.label)];

    test('minutes, hours, seconds', () {
      expect(parse('Simmer for 10 minutes.'), [(600, null, '10 min')]);
      expect(parse('Bake 1 hr, then rest 30 secs'), [(3600, null, '1 h'), (30, null, '30 s')]);
      expect(parse('Rise 2h'), [(7200, null, '2 h')]);
      expect(parse('Cook 1.5 hours'), [(5400, null, '1 h 30 min')]);
      expect(parse('Cook 1½ hours'), [(5400, null, '1 h 30 min')]);
    });

    test('ranges alert at the lower bound and keep the full label', () {
      expect(parse('Roast 1-2 hrs'), [(3600, 7200, '1–2 h')]);
      expect(parse('Fry 10–12 min until golden'), [(600, 720, '10–12 min')]);
      expect(parse('Boil 5 to 7 minutes'), [(300, 420, '5–7 min')]);
    });

    test('compound durations make one timer', () {
      expect(parse('Bake for 1 hour 30 minutes'), [(5400, null, '1 h 30 min')]);
      expect(parse('Bake for 1 hour and 15 minutes'), [(4500, null, '1 h 15 min')]);
      expect(parse('half an hour'), [(1800, null, '30 min')]);
    });

    test('Hindi and Marathi words, Devanagari digits', () {
      expect(latinDigits('१२३४५६७८९०'), '1234567890');
      expect(parse('धीमी आंच पर १० मिनट पकाएं'), [(600, null, '10 min')]);
      expect(parse('२ घंटे भिगो दें'), [(7200, null, '2 h')]);
      expect(parse('१०-१२ मिनट तक तलें'), [(600, 720, '10–12 min')]);
      expect(parse('५ ते ७ मिनिटे शिजवा'), [(300, 420, '5–7 min')]);
      expect(parse('१ तास ठेवा'), [(3600, null, '1 h')]);
      expect(parse('30 सेकंड'), [(30, null, '30 s')]);
      expect(parse('आधा घंटा'), [(1800, null, '30 min')]);
    });

    test('no false positives', () {
      expect(parse('Add 2 cups of flour and 4 eggs, serves 4'), isEmpty);
      expect(parse('Preheat to 180°C'), isEmpty);
      expect(parse('Use a 10 inch pan'), isEmpty);
    });

    test('match offsets point into the original text', () {
      const text = 'धीमी आंच पर १० मिनट पकाएं';
      final t = parseTimers(text).single;
      expect(text.substring(t.start, t.end), '१० मिनट');
    });

    test('clock format', () {
      expect(formatClock(const Duration(seconds: 545)), '9:05');
      expect(formatClock(const Duration(hours: 1, minutes: 2)), '1:02:00');
      expect(formatClock(const Duration(seconds: -3)), '0:00');
    });
  });

  group('scaling', () {
    test('nice fraction rounding', () {
      expect(roundNice(0.5), 0.5);
      expect(roundNice(0.3), closeTo(1 / 3, 1e-9));
      expect(roundNice(0.7), closeTo(2 / 3, 1e-9));
      expect(roundNice(1.26), 1.25);
      expect(roundNice(2.9), 3);
      expect(roundNice(12.4), 12);
      expect(roundNice(337.5), 340);
      expect(roundNice(0.05), 0.05, reason: 'tiny amounts never round to 0');
      expect(formatQuantity(roundNice(0.3)), '⅓');
      expect(formatQuantity(roundNice(1.5)), '1½');
    });

    test('scales quantity and quantity_max', () {
      final i = scaleIngredient(ing('2-3 cloves garlic', q: 2, max: 3, unit: 'clove', item: 'garlic'), 1.5);
      expect((i.quantity, i.quantityMax, i.unit, i.raw), (3, 4.5, 'clove', '2-3 cloves garlic'));
      final half = scaleIngredient(ing('1 cup rice', q: 1, unit: 'cup', item: 'rice'), 0.5);
      expect(formatQuantity(half.quantity!), '½');
      final third = scaleIngredient(ing('1 cup milk', q: 1, unit: 'cup', item: 'milk'), 1 / 3);
      expect(formatQuantity(third.quantity!), '⅓');
    });

    test('never scales to-taste lines or lines without a quantity', () {
      final salt = ing('1 tsp salt, to taste', q: 1, unit: 'tsp', item: 'salt', note: 'to taste');
      expect(scaleIngredient(salt, 4).quantity, 1);
      expect(scaleIngredient(ing('नमक स्वादानुसार', q: 1, item: 'नमक'), 4).quantity, 1);
      final oil = ing('oil for frying');
      expect(identical(scaleIngredient(oil, 3), oil), isTrue);
    });

    test('serving steps run from ½× to 10×', () {
      final s = servingSteps(4);
      expect(s.first, 2);
      expect(s.last, 40);
      expect(s, contains(4.0));
      expect(stepFrom(s, 4, 1), 5);
      expect(stepFrom(s, 2, -1), 2, reason: 'clamped');
      final one = servingSteps(1);
      expect(one.first, 0.5);
      expect(stepFrom(one, 0.5, 1), 1);
      expect(stepFrom(multiplierSteps, 1, 1), 1.5);
    });

    test('display-only: the stored recipe is untouched', () {
      final r = Recipe(
        id: 'r',
        title: 'T',
        servings: 2,
        ingredientGroups: [
          IngredientGroup(
            items: [ing('200 g flour', q: 200, unit: 'g', item: 'flour')],
          ),
        ],
        steps: const [RecipeStep(text: 'Bake at 180°C for 20 minutes')],
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      );
      final shown = presentRecipe(r, factor: 2, units: UnitSystem.us);
      expect(shown.ingredientGroups.single.items.single.unit, 'oz');
      expect(shown.steps.single.text, 'Bake at 350°F for 20 minutes');
      expect(r.ingredientGroups.single.items.single.quantity, 200);
      expect(r.steps.single.text, 'Bake at 180°C for 20 minutes');
    });
  });

  group('units', () {
    Ingredient conv(Ingredient i, UnitSystem s) => convertIngredient(i, s);
    String text(Ingredient i) => ingredientText(i);

    test('metric to US', () {
      expect(text(conv(ing('100 g butter', q: 100, unit: 'g', item: 'butter'), UnitSystem.us)), '3½ oz butter');
      expect(text(conv(ing('1 kg chicken', q: 1, unit: 'kg', item: 'chicken'), UnitSystem.us)), '2¼ lb chicken');
      expect(text(conv(ing('250 ml milk', q: 250, unit: 'ml', item: 'milk'), UnitSystem.us)), '1 cup milk');
      expect(text(conv(ing('30 ml oil', q: 30, unit: 'ml', item: 'oil'), UnitSystem.us)), '2 tbsp oil');
      expect(text(conv(ing('5 ml vanilla', q: 5, unit: 'ml', item: 'vanilla'), UnitSystem.us)), '1 tsp vanilla');
    });

    test('US to metric', () {
      expect(text(conv(ing('8 oz cheese', q: 8, unit: 'oz', item: 'cheese'), UnitSystem.metric)), '225 g cheese');
      expect(text(conv(ing('2 lb beef', q: 2, unit: 'lb', item: 'beef'), UnitSystem.metric)), '905 g beef');
      expect(text(conv(ing('1 cup water', q: 1, unit: 'cup', item: 'water'), UnitSystem.metric)), '235 ml water');
      expect(text(conv(ing('5 cups stock', q: 5, unit: 'cup', item: 'stock'), UnitSystem.metric)), '1.2 l stock');
    });

    test('ranges share one unit', () {
      final i = conv(ing('1-2 cups rice', q: 1, max: 2, unit: 'cup', item: 'rice'), UnitSystem.metric);
      expect((i.quantity, i.quantityMax, i.unit), (235, 475, 'ml'));
    });

    test('spoons, Indian measures and unknown units stay', () {
      for (final (raw, unit) in [('1 tsp cumin', 'tsp'), ('1 katori dal', 'katori'), ('1 pinch hing', 'pinch')]) {
        final i = ing(raw, q: 1, unit: unit, item: raw.split(' ').last);
        expect(identical(conv(i, UnitSystem.metric), i), isTrue, reason: raw);
        expect(identical(conv(i, UnitSystem.us), i), isTrue, reason: raw);
      }
      final g = ing('100 g flour', q: 100, unit: 'g', item: 'flour');
      expect(identical(conv(g, UnitSystem.metric), g), isTrue, reason: 'already metric');
      expect(identical(conv(g, UnitSystem.original), g), isTrue);
    });

    test('temperatures in step text', () {
      expect(convertTemperatures('Preheat the oven to 180°C.', UnitSystem.us), 'Preheat the oven to 350°F.');
      expect(convertTemperatures('Bake at 200 C', UnitSystem.us), 'Bake at 200 C', reason: 'no degree mark');
      expect(convertTemperatures('Bake at 220C', UnitSystem.us), 'Bake at 425°F');
      expect(convertTemperatures('Heat to 350°F', UnitSystem.metric), 'Heat to 175°C');
      expect(convertTemperatures('Oil at 350-375 degrees F', UnitSystem.metric), 'Oil at 175–190°C');
      expect(convertTemperatures('Bring to 100 °C', UnitSystem.us), 'Bring to 210°F');
      expect(convertTemperatures('180°C', UnitSystem.metric), '180°C');
      expect(convertTemperatures('180°C', UnitSystem.original), '180°C');
      expect(convertTemperatures('Add 2 cups', UnitSystem.metric), 'Add 2 cups');
    });
  });
}
