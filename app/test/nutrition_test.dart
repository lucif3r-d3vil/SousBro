import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/data/db/database.dart' show NutritionMatchRow;
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/import/ingredients.dart';
import 'package:sousbro/import/llm/client.dart';
import 'package:sousbro/plan/meal_plan.dart';
import 'package:sousbro/nutrition/ai_match.dart';
import 'package:sousbro/nutrition/estimate.dart';
import 'package:sousbro/nutrition/foods.dart';
import 'package:sousbro/nutrition/plan_nutrition.dart';
import 'package:sousbro/nutrition/resolver.dart';

class FakeChat implements ChatJsonClient {
  FakeChat(Iterable<Object> replies) : _replies = Queue.of(replies);
  final Queue<Object> _replies;
  final sent = <List<Map<String, String>>>[];

  @override
  Future<String> chatJson(List<Map<String, String>> messages, {CancelToken? cancelToken}) async {
    sent.add(List.of(messages));
    final r = _replies.removeFirst();
    if (r is LlmError) throw r;
    return r is String ? r : jsonEncode(r);
  }
}

final table = FoodTable.parse(File('assets/nutrition/foods.json').readAsStringSync());

Food food(String id) => table.byId(id)!;

/// Grams of [line] (parsed like an import) with its offline match.
double? grams(String line) {
  final i = parseIngredient(line);
  return gramsOf(i, table.match(i.item)!);
}

Recipe recipe(List<String> lines, {double? servings = 4}) => Recipe(
  id: 'r',
  title: 'Test',
  servings: servings,
  ingredientGroups: [IngredientGroup(items: [for (final l in lines) parseIngredient(l)])],
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

void main() {
  group('the bundled table', () {
    test('is the USDA build with every food complete', () {
      expect(table.foods.length, greaterThanOrEqualTo(400));
      expect(table.fdcRelease.keys.join(' '), contains('SR Legacy'));
      for (final f in table.foods) {
        expect(f.per100g.kcal, greaterThanOrEqualTo(0), reason: f.id);
        expect(f.description, isNotEmpty);
      }
    });

    test("every food's own name matches that food", () {
      final wrong = [
        for (final f in table.foods)
          if (table.match(f.name)?.id != f.id) '${f.name} -> ${table.match(f.name)?.id}',
      ];
      expect(wrong, isEmpty);
    });

    test('proxies say what they were matched to', () {
      expect(food('jaggery').matchLabel, '≈ jaggery (matched to: sugars, brown)');
      expect(food('onion').matchLabel, 'onion (matched to: onions, raw)');
      expect(food('paneer').matchLabel, '≈ paneer (matched to: queso fresco)');
      expect(food('paneer').per100g.carbs, lessThan(5), reason: 'paneer is a fresh cheese, nearly carb-free');
      expect(food('dal').source, 'fn');
    });
  });

  group('matching', () {
    test('English, Hindi and Marathi names, romanised or in Devanagari', () {
      final cases = {
        'Onions, finely chopped': 'onion',
        'kanda': 'onion',
        'प्याज': 'onion',
        'बटाटा': 'potato',
        'aloo': 'potato',
        'हळद': 'haldi',
        'turmeric powder': 'haldi',
        'kothimbir': 'coriander-leaf',
        'cumin seeds': 'jeera',
        'gud': 'jaggery',
        'गूळ': 'jaggery',
        'toor dal': 'toor-dal',
        'तूर डाळ': 'toor-dal',
        'besan': 'besan',
        'पनीर': 'paneer',
        'cottage cheese': 'paneer',
        'hing': null,
        'kokum': null,
      };
      cases.forEach((name, id) => expect(table.match(name)?.id, id, reason: name));
    });

    test('cooked lines match cooked foods, the longest part of a name wins', () {
      expect(table.match('boiled chickpeas')!.id, 'cooked-chickpea');
      expect(table.match('chickpeas')!.id, 'chickpea');
      expect(table.match('boiled potatoes')!.id, 'boiled-potato');
      expect(table.match('leftover rice')!.id, 'cooked-rice');
      expect(table.match('boiled eggs')!.id, 'boiled-egg');
      expect(table.match('boneless chicken breast pieces')!.id, 'chicken-breast');
      expect(table.match('red chilli powder')!.id, 'red-chilli-powder');
      expect(table.match('coconut oil')!.id, 'coconut-oil');
    });

    test('a user choice wins, then the offline map, then a cached AI pick', () {
      NutritionMatchRow row(String key, String? id, String source) =>
          NutritionMatchRow(key: key, foodId: id, source: source, updatedAt: DateTime.utc(2026));
      final r = NutritionResolver(table, {
        'paneer': row('paneer', 'ricotta', 'user'),
        'onion': row('onion', 'leek', 'ai'),
        'kokum': row('kokum', 'tamarind', 'ai'),
        'garlic': row('garlic', null, 'user'),
      });
      expect(r.resolve('paneer'), (food('ricotta'), MatchSource.user));
      expect(r.resolve('onion'), (food('onion'), MatchSource.offline));
      expect(r.resolve('kokum'), (food('tamarind'), MatchSource.ai));
      expect(r.resolve('garlic'), (null, MatchSource.none));
    });
  });

  group('grams', () {
    test('mass, volume via density, katori', () {
      expect(grams('200 g paneer'), 200);
      expect(grams('1 kg chicken'), 1000);
      expect(grams('1 cup milk'), closeTo(236.588 * food('milk').gramsPerMl!, 0.001));
      expect(grams('2 tbsp ghee'), closeTo(2 * 14.7868 * 0.91, 0.001));
      expect(grams('1 katori toor dal'), closeTo(150 * food('toor-dal').gramsPerMl!, 0.001));
    });

    test('pieces by size, cloves, inches, and a weight in the note', () {
      expect(grams('1 medium onion'), 110);
      expect(grams('1 large onion'), 150);
      expect(grams('2 onions'), 220); // no size: medium
      expect(grams('3 cloves garlic'), 9);
      expect(grams('1 inch ginger'), 6);
      expect(grams('2 eggs'), 100);
      expect(grams('1 (400 g) can tomatoes'), 400);
    });

    test('ranges use the lower bound', () {
      expect(grams('2-3 green chillies'), 10);
      expect(grams('1 to 2 cups rice'), closeTo(236.588 * food('white-rice').gramsPerMl!, 0.001));
    });

    test('a pinch is 0 g and leaves the coverage alone; to taste is listed, not counted', () {
      final e = NutritionResolver(table, const {}).estimate(
        recipe(['200 g paneer', 'a pinch of hing', 'Salt to taste', 'Oil for frying']),
      );
      expect(e.lines.map((l) => l.status), [
        LineStatus.counted,
        LineStatus.negligible,
        LineStatus.toTaste,
        LineStatus.toTaste,
      ]);
      expect(e.considered, 1);
      expect(e.counted, 1);
      expect(e.coverageLabel, 'Estimate · based on 1 of 1 ingredients');
    });
  });

  group('not eaten', () {
    test('tea leaves are strained out: 0 g, listed, left out of the coverage', () {
      final e = NutritionResolver(table, const {}).estimate(
        recipe(['2 cups milk', '2 tsp chai patti', '1 tbsp tea leaves', '2 tsp sugar']),
      );
      expect(e.lines.map((l) => l.status), [
        LineStatus.counted,
        LineStatus.removed,
        LineStatus.removed,
        LineStatus.counted,
      ]);
      expect(e.lines[1].macros, Macros.zero);
      expect(e.coverageLabel, 'Estimate · based on 2 of 2 ingredients');
      expect(e.skipped.map((l) => l.ingredient.raw), ['2 tsp chai patti', '1 tbsp tea leaves']);
    });

    test('whole spices are taken out only when the line says "whole"', () {
      final e = NutritionResolver(table, const {}).estimate(
        recipe([
          '2 whole bay leaves',
          '1 cinnamon stick (whole)',
          '2 whole star anise',
          '4 whole cloves',
          '1 tsp cinnamon powder',
          '2 bay leaves',
          '1 cup basmati rice',
        ]),
      );
      expect(e.lines.map((l) => l.status), [
        LineStatus.removed,
        LineStatus.removed,
        LineStatus.removed,
        LineStatus.removed,
        LineStatus.counted,
        LineStatus.counted,
        LineStatus.counted,
      ]);
      expect(e.considered, 3);
    });
  });

  group('estimate', () {
    test('totals, per serving and scaling', () {
      final r = recipe(['200 g paneer', '100 g onion'], servings: 2);
      final resolver = NutritionResolver(table, const {});
      final e = resolver.estimate(r);
      final expected = food('paneer').per100g * 2 + food('onion').per100g;
      expect(e.total.kcal, closeTo(expected.kcal, 1e-9));
      expect(e.perServing!.kcal, closeTo(expected.kcal / 2, 1e-9));

      final doubled = resolver.estimate(r, factor: 2);
      expect(doubled.total.kcal, closeTo(expected.kcal * 2, 1e-9));
      expect(doubled.servings, 4);
      expect(doubled.perServing!.kcal, closeTo(e.perServing!.kcal, 1e-9));
    });

    test('no value under 50% coverage', () {
      final resolver = NutritionResolver(table, const {});
      final half = resolver.estimate(recipe(['200 g paneer', '1 tsp kokum']));
      expect(half.coverage, 0.5);
      expect(half.enough, isTrue);
      final low = resolver.estimate(recipe(['200 g paneer', '1 tsp kokum', '2 tbsp mystery paste']));
      expect(low.counted, 1);
      expect(low.considered, 3);
      expect(low.enough, isFalse);
      expect(resolver.estimate(recipe(['Salt to taste'])).enough, isFalse);
    });

    test('macro split by energy', () {
      final s = macroSplit(const Macros(protein: 10, carbs: 10, fat: 10));
      expect(s.protein + s.carbs + s.fat, closeTo(1, 1e-9));
      expect(s.fat, closeTo(90 / 170, 1e-9));
      expect(macroSplit(Macros.zero).protein, 0);
    });
  });

  group('AI shortlist', () {
    final items = matchItems(table, ['kokum', 'kokum', 'sambar onions']);

    test('one item per name, candidates from the table only', () {
      expect(items.map((i) => i.ingredient), ['sambar onions']);
      expect(items.single.candidates.map((f) => f.id), contains('shallot'));
      final input = jsonEncode(matchInput(items));
      expect(input, isNot(contains('per100')));
      expect(RegExp(r'\d+\.\d').hasMatch(input), isFalse, reason: 'no nutrition values are sent');
    });

    test('a reply with numbers, extra keys or a made-up id is refused', () {
      final ok = {
        'matches': [
          {'n': 1, 'id': 'shallot'},
        ],
      };
      expect(validateMatches(ok, items), {'sambar onion': 'shallot'});
      for (final bad in [
        {
          'matches': [
            {'n': 1, 'id': 'shallot', 'kcal': 72},
          ],
        },
        {
          'matches': [
            {'n': 1, 'id': 72},
          ],
        },
        {
          'matches': [
            {'n': 1, 'id': 'butter'},
          ],
        },
        {
          'matches': [
            {'n': 1, 'id': 'shallot'},
          ],
          'nutrition': {'kcal': 72},
        },
        {
          'matches': [
            {'n': 2, 'id': 'shallot'},
          ],
        },
      ]) {
        expect(() => validateMatches(bad, items), throwsFormatException, reason: jsonEncode(bad));
      }
      expect(validateMatches({
        'matches': [
          {'n': 1, 'id': null},
        ],
      }, items), {'sambar onion': null});
    });

    test('a bad reply is retried once with the errors, then fails', () async {
      final good = FakeChat([
        {
          'matches': [
            {'n': 1, 'id': 'shallot', 'grams': 30},
          ],
        },
        {
          'matches': [
            {'n': 1, 'id': 'shallot'},
          ],
        },
      ]);
      expect(await pickMatches(good, items), {'sambar onion': 'shallot'});
      expect(good.sent.last.last['content'], contains('exactly "n" and "id"'));

      final bad = FakeChat([
        {'kcal': 1},
        {'kcal': 1},
      ]);
      await expectLater(pickMatches(bad, items), throwsA(isA<MatchError>()));
    });
  });

  group('meal plan', () {
    final resolver = NutritionResolver(table, const {});
    final estimates = {
      'dal': resolver.estimate(recipe(['200 g toor dal', '2 tbsp ghee'], servings: 4)),
      'mystery': resolver.estimate(recipe(['1 tsp kokum', '2 tbsp mystery paste'])),
      'multi': resolver.estimate(recipe(['100 g paneer'], servings: null)),
    };
    PlanEntry entry(String? recipeId, {double? recipeServings, double? servings, String? note}) => PlanEntry(
      id: '${recipeId ?? note}',
      day: '2026-12-21',
      slot: MealSlot.values.first,
      position: 0,
      recipeId: recipeId,
      recipeServings: recipeServings,
      servings: servings,
      note: note,
    );

    test("an entry uses its own servings; notes and recipes without enough data don't count", () {
      final dal = estimates['dal']!.total;
      expect(entryMacros(entry('dal', recipeServings: 4, servings: 2), estimates)!.kcal, closeTo(dal.kcal / 2, 1e-9));
      expect(entryMacros(entry('dal', recipeServings: 4), estimates)!.kcal, closeTo(dal.kcal, 1e-9));
      // A recipe without servings: the entry's servings are a multiplier.
      expect(
        entryMacros(entry('multi', servings: 3), estimates)!.kcal,
        closeTo(food('paneer').per100g.kcal * 3, 1e-9),
      );
      expect(entryMacros(entry('mystery'), estimates), isNull);
      expect(entryMacros(entry(null, note: 'Eat out'), estimates), isNull);
    });

    test('daily totals add the entries with an estimate and say how many', () {
      final d = dayNutrition([
        entry('dal', recipeServings: 4, servings: 1),
        entry('multi', servings: 1),
        entry('mystery'),
        entry(null, note: 'Fruit'),
      ], estimates);
      final expected = estimates['dal']!.total * 0.25 + food('paneer').per100g;
      expect(d.total.kcal, closeTo(expected.kcal, 1e-9));
      expect(d.total.protein, closeTo(expected.protein, 1e-9));
      expect((d.counted, d.recipes), (2, 3));
    });
  });
}
