import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/askbro/ask_query.dart';
import 'package:sousbro/askbro/bro_ai.dart';
import 'package:sousbro/askbro/ingredient_rules.dart';
import 'package:sousbro/askbro/scorer.dart';
import 'package:sousbro/data/db/database.dart';
import 'package:sousbro/data/db/plan_queries.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/import/ingredients.dart';
import 'package:sousbro/import/llm/client.dart';

Recipe _r(
  String id,
  List<String> lines, {
  String? title,
  int? total,
  String? meal,
  String? cuisine,
  List<String> tags = const [],
  String? mark,
  int stepCount = 3,
  DateTime? deleted,
}) => Recipe(
  id: id,
  title: title ?? id,
  totalMin: total,
  mealType: meal,
  cuisine: cuisine,
  tags: tags,
  dietMark: mark,
  ingredientGroups: [
    IngredientGroup(items: [for (final l in lines) parseIngredient(l)]),
  ],
  steps: [for (var i = 0; i < stepCount; i++) RecipeStep(text: 'Step $i')],
  createdAt: DateTime.utc(2026, 1, 1),
  updatedAt: DateTime.utc(2026, 1, 1),
  deletedAt: deleted,
);

/// Answers with canned replies in order and keeps every request.
class _FakeLlm implements ChatJsonClient {
  _FakeLlm(this.replies);
  final List<Object> replies; // String reply, or an LlmError to throw
  final calls = <List<Map<String, String>>>[];

  @override
  Future<String> chatJson(List<Map<String, String>> messages, {CancelToken? cancelToken}) async {
    calls.add(List.of(messages));
    final next = replies.removeAt(0);
    if (next is LlmError) throw next;
    return next as String;
  }
}

String _recipeJson(List<String> lines, {String title = 'Palak paneer', String? description}) => jsonEncode({
  'title': title,
  'description': description,
  'servings': null,
  'prep_min': 10,
  'cook_min': 20,
  'total_min': 30,
  'ingredient_groups': [
    {'name': null, 'items': lines},
  ],
  'steps': ['Blanch the spinach.', 'Cook with paneer.'],
  'tags': ['dinner'],
  'cuisine': 'Indian',
  'meal_type': 'dinner',
  'diet': [],
  'author': null,
  'language': null,
  'notes': null,
  'nutrition': {'kcal': 9999},
});

void main() {
  group('diet rules', () {
    test('veg: meat, fish and eggs out; eggless and eggplant fine', () {
      expect(dietViolation('chicken thighs', AskDiet.veg), isNotNull);
      expect(dietViolation('2 eggs', AskDiet.veg), isNotNull);
      expect(dietViolation('paneer', AskDiet.veg), isNull);
      expect(dietViolation('eggless mayo', AskDiet.veg), isNull);
      expect(dietViolation('eggplant', AskDiet.veg), isNull);
    });

    test('eggetarian: eggs fine, meat and fish not, eggplant fine', () {
      expect(dietViolation('2 eggs, beaten', AskDiet.eggetarian), isNull);
      expect(dietViolation('egg yolks', AskDiet.eggetarian), isNull);
      expect(dietViolation('anda', AskDiet.eggetarian), isNull);
      expect(dietViolation('eggplant', AskDiet.eggetarian), isNull);
      expect(dietViolation('chicken', AskDiet.eggetarian), isNotNull);
      expect(dietViolation('prawns', AskDiet.eggetarian), isNotNull);
    });

    test('vegan: dairy, ghee and honey out; coconut milk and peanut butter fine', () {
      for (final no in ['paneer', 'ghee', 'honey', 'butter', 'dahi', 'malai', '1 cup milk', 'egg']) {
        expect(dietViolation(no, AskDiet.vegan), isNotNull, reason: no);
      }
      for (final ok in ['coconut milk', 'peanut butter', 'tofu', 'vegan butter', 'eggplant', 'butternut squash']) {
        expect(dietViolation(ok, AskDiet.vegan), isNull, reason: ok);
      }
    });

    test('Jain: onion, garlic, ginger and roots out, also in Hindi/Marathi; dry ginger fine', () {
      for (final no in [
        'onion',
        'kanda',
        'garlic cloves',
        'lasun',
        'lehsun',
        'adrak',
        'aale',
        'aloo',
        'batata',
        'potatoes',
        'carrot',
        'beetroot',
        'mooli',
        'sweet potato',
        'spring onions',
        'egg',
      ]) {
        expect(dietViolation(no, AskDiet.jain), isNotNull, reason: no);
      }
      for (final ok in ['tomato', 'dry ginger powder', 'eggplant', 'paneer', 'cabbage', 'asafoetida']) {
        expect(dietViolation(ok, AskDiet.jain), isNull, reason: ok);
      }
    });

    test("the user's veg mark wins for veg; a non-veg mark keeps the recipe out", () {
      expect(recipeDietViolation(_r('a', ['2 eggs'], mark: 'veg'), AskDiet.veg), isNull);
      expect(recipeDietViolation(_r('b', ['1 cup rice'], mark: 'nonveg'), AskDiet.veg), isNotNull);
      expect(recipeDietViolation(_r('c', ['1 cup rice'], mark: 'nonveg'), AskDiet.eggetarian), isNotNull);
      expect(recipeDietViolation(_r('d', ['3 eggs'], mark: 'nonveg'), AskDiet.eggetarian), isNull);
      expect(recipeDietViolation(_r('e', ['1 onion'], mark: 'veg'), AskDiet.jain), isNotNull);
    });
  });

  group('avoid list', () {
    test('peanuts catch groundnut, moongphali, shengdana and Devanagari names', () {
      for (final hit in [
        'roasted peanuts',
        'groundnut oil',
        'moongphali',
        'shengdana kut',
        'मूंगफली',
        'peanut butter',
        'Shengdane',
      ]) {
        expect(avoidHit(hit, ['Peanuts']), 'Peanuts', reason: hit);
      }
      expect(avoidHit('cashews', ['peanuts']), isNull);
    });

    test('egg never catches eggplant; nuts catch kaju but not nutmeg; dairy keeps coconut milk', () {
      expect(avoidHit('eggplant', ['egg']), isNull);
      expect(avoidHit('baingan', ['egg']), isNull);
      expect(avoidHit('2 eggs', ['egg']), 'egg');
      expect(avoidHit('anda', ['eggs']), 'eggs');
      expect(avoidHit('kaju', ['nuts']), 'nuts');
      expect(avoidHit('nutmeg', ['nuts']), isNull);
      expect(avoidHit('coconut milk', ['dairy']), isNull);
      expect(avoidHit('ghee', ['dairy']), 'dairy');
      expect(avoidHit('coconut milk', ['coconut']), 'coconut');
    });

    test('Hindi/Marathi synonyms fold through the grocery names', () {
      expect(avoidHit('kanda, chopped', ['onion']), 'onion');
      expect(avoidHit('tamatar', ['tomatoes']), 'tomatoes');
      expect(avoidHit('alambi', ['mushroom']), 'mushroom');
      expect(avoidHit('vangi', ['eggplant']), 'eggplant');
    });
  });

  group('saved suggestions', () {
    final recipes = [
      _r('quick', ['200 g paneer', '1 tsp chilli powder'], title: 'Chilli paneer', total: 15, meal: 'dinner'),
      _r('slow', ['1 cup rajma', '1 onion'], title: 'Rajma', total: 90, meal: 'dinner'),
      _r('chicken', ['500 g chicken'], title: 'Chicken curry', total: 20, meal: 'dinner'),
      _r('peanut', ['1/2 cup shengdana', '1 cup sabudana'], title: 'Sabudana khichdi', total: 20, meal: 'breakfast'),
      _r('gone', ['1 cup rice'], title: 'Deleted rice', total: 10, deleted: DateTime.utc(2026, 2, 1)),
    ];

    test('hard excludes: deleted, diet and avoid list are never returned', () {
      final ranked = rankSaved(const AskQuery(diet: AskDiet.veg, avoid: ['peanuts']), recipes);
      expect(ranked.map((s) => s.recipe.id), unorderedEquals(['quick', 'slow']));
    });

    test('Jain excludes onion and root vegetables (sabudana too)', () {
      final ranked = rankSaved(const AskQuery(diet: AskDiet.jain), recipes);
      expect(ranked.map((s) => s.recipe.id), ['quick']);
    });

    test('time, meal, taste and on-hand push the best first, with a why', () {
      final q = const AskQuery(
        time: TimeLimit.quick,
        meal: Meal.dinner,
        taste: Taste.spicy,
        diet: AskDiet.veg,
        onHand: ['paneer'],
      );
      final top = rankSaved(q, recipes).first;
      expect(top.recipe.id, 'quick');
      expect(top.why, contains('15 min'));
      expect(top.why, contains('uses your paneer'));
      expect(top.why, startsWith('Veg'));
    });

    test('everything skipped still ranks every allowed recipe', () {
      expect(rankSaved(const AskQuery(), recipes).length, 4);
    });
  });

  group('what can I cook', () {
    final recipes = [
      _r('pp', ['250 g paneer', '1 bunch palak', '1 tomato', '1 tsp salt', '1 tbsp oil'], title: 'Palak paneer'),
      _r('mp', ['200 g paneer', '1 cup peas', '2 tomatoes', '1 tbsp cream'], title: 'Matar paneer'),
      _r('ck', ['500 g chicken', '1 tomato'], title: 'Chicken'),
      _r('dal', ['1 cup toor dal', 'salt to taste'], title: 'Dal'),
    ];

    test('ranked by coverage, staples count, missing listed, unrelated recipes left out', () {
      final out = rankByCoverage(recipes, ['paneer', 'spinach', 'tamatar'], staples: const ['salt', 'oil']);
      // Matar paneer and chicken both have 50%: fewer missing items first.
      expect(out.map((m) => m.recipe.id), ['pp', 'ck', 'mp']);
      expect(out[0].label, 'You have 4 of 5');
      expect(out[0].missing, ['Palak']); // "palak" isn't folded into spinach
      expect(out[2].missing, ['Peas', 'Cream']);
      expect(out[2].label, 'You have 2 of 4');
    });

    test('diet and avoid apply here too', () {
      final out = rankByCoverage(recipes, ['tomato'], diet: AskDiet.veg, avoid: const ['cream']);
      expect(out.map((m) => m.recipe.id), ['pp']);
    });

    test('"add missing" puts items on the grocery list once; ticked items then cover the recipe', () async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final match = rankByCoverage(recipes, ['paneer', 'tomato']).firstWhere((m) => m.recipe.id == 'mp');
      expect(match.missing, ['Peas', 'Cream']);
      expect(await db.addMissingGroceryItems(match.missing), 2);
      expect(await db.addMissingGroceryItems(['peas', ' ']), 0, reason: 'already on the list');
      final list = await db.watchGrocery().first;
      expect(list.map((g) => g.key), unorderedEquals(['pea', 'cream']));
      for (final g in list) {
        await db.setGroceryChecked(g.id, true);
      }
      final ticked = [
        for (final g in await db.watchGrocery().first)
          if (g.checked) g.name,
      ];
      final again = rankByCoverage(recipes, ['paneer', 'tomato', ...ticked]).firstWhere((m) => m.recipe.id == 'mp');
      expect(again.coverage, 1.0);
      expect(again.missing, isEmpty);
    });
  });

  group('AI ideas', () {
    test('valid ideas pass; extras beyond 3, diet breaks, avoid hits and health claims are dropped', () {
      final out = validateIdeas({
        'ideas': [
          {'title': 'Paneer bhurji', 'line': 'Scrambled paneer.', 'why': 'Quick and spicy'},
          {'title': 'Chicken 65', 'line': 'Fried chicken.', 'why': 'Spicy'},
          {'title': 'Peanut chaat', 'line': 'Tangy.', 'why': 'Snack'},
          {'title': 'Detox soup', 'line': 'A healthy bowl.', 'why': 'Boosts immunity'},
          {'title': 'Masala corn', 'line': 'Buttery corn.', 'why': 'Snack'},
          {'title': 'Veg pulao', 'line': 'Rice.', 'why': 'Easy'},
          {'title': 'Tomato rice', 'line': 'Rice.', 'why': 'Easy'},
        ],
      }, const AskQuery(diet: AskDiet.veg, avoid: ['peanuts']));
      expect(out.ideas.map((i) => i.title), ['Paneer bhurji', 'Masala corn', 'Veg pulao']);
      expect(out.dropped, hasLength(3));
    });

    test('bad shape is retried once with the error, then fails cleanly', () async {
      final llm = _FakeLlm(['{"ideas": "nope"}', '{"oops": 1}']);
      await expectLater(askIdeas(llm, const AskQuery()), throwsA(isA<BroError>()));
      expect(llm.calls, hasLength(2));
      expect(llm.calls[1].last['content'], contains('did not match'));
    });

    test('the answers go in as delimited data; skipped questions are left out', () async {
      final llm = _FakeLlm(['{"ideas": [{"title": "Poha", "line": "Flattened rice.", "why": "Light breakfast"}]}']);
      final ideas = await askIdeas(
        llm,
        const AskQuery(meal: Meal.breakfast, avoid: ['peanuts']),
        exclude: {'Upma'},
      );
      expect(ideas.single.title, 'Poha');
      final user = llm.calls.single.last['content']!;
      expect(user, startsWith('<<<SOUSBRO_ASK_JSON_START>>>'));
      expect(user, contains('"never_use":["peanuts"]'));
      expect(user, contains('"exclude_titles":["Upma"]'));
      expect(user, isNot(contains('mood')));
    });

    test('no key: Bro says so without any call', () async {
      final ai = BroAi(loadChain: () async => null);
      expect(await ai.ideas(const AskQuery()), isA<BroNeedsKey<List<BroIdea>>>());
    });
  });

  group('AI recipe', () {
    const idea = BroIdea(title: 'Palak paneer', line: 'Spinach and paneer.', why: 'Veg dinner');

    test('strict JSON becomes an ai_generated recipe: parsed quantities, no source, no AI nutrition', () async {
      final llm = _FakeLlm([
        _recipeJson([
          '250 g paneer, cubed',
          '2 bunches palak',
          '1 tsp salt',
        ], description: 'Creamy and mild. Great for weight loss and immunity!'),
      ]);
      final out = await writeBroRecipe(llm, const AskQuery(people: 3, diet: AskDiet.veg), idea);
      final r = out.recipe;
      expect(out.warnings, isEmpty);
      expect(r.extractionMethod, 'ai_generated');
      expect(r.sourcePlatform, 'sousbro-ai');
      expect(r.sourceUrl, isNull);
      expect(r.nutrition, isNull);
      expect(r.servings, 3);
      expect(r.needsCheck, isTrue);
      final paneer = r.ingredientGroups.single.items.first;
      expect((paneer.quantity, paneer.unit, paneer.item), (250, 'g', 'paneer'));
      expect(r.description, 'Creamy and mild.', reason: 'health claims are cut');
    });

    test('a diet or avoid break is regenerated once; a clean second try has no warnings', () async {
      final llm = _FakeLlm([
        _recipeJson(['250 g paneer', '2 tbsp peanut oil', '1 onion']),
        _recipeJson(['250 g paneer', '2 tbsp sunflower oil', '1 tomato']),
      ]);
      final out = await writeBroRecipe(llm, const AskQuery(diet: AskDiet.jain, avoid: ['peanuts']), idea);
      expect(llm.calls, hasLength(2));
      expect(llm.calls[1].last['content'], allOf(contains('peanut oil'), contains('onion')));
      expect(out.warnings, isEmpty);
    });

    test('still breaking after the regeneration: the recipe comes back with clear warnings', () async {
      final llm = _FakeLlm([
        _recipeJson(['250 g paneer', '1 cup shengdana']),
        _recipeJson(['250 g paneer', '2 eggs', '1/2 cup moongphali']),
      ]);
      final out = await writeBroRecipe(llm, const AskQuery(diet: AskDiet.veg, avoid: ['peanuts']), idea);
      expect(llm.calls, hasLength(2));
      expect(out.warnings, hasLength(2));
      expect(out.warnings.join(' '), allOf(contains('egg'), contains('peanuts')));
    });

    test('invalid JSON is retried once, then fails cleanly; AI errors fail at once', () async {
      final bad = _FakeLlm(['not json', '{"title": ""}']);
      await expectLater(writeBroRecipe(bad, const AskQuery(), idea), throwsA(isA<BroError>()));
      expect(bad.calls, hasLength(2));
      final down = _FakeLlm([const LlmError('quota')]);
      await expectLater(
        writeBroRecipe(down, const AskQuery(), idea),
        throwsA(isA<BroError>().having((e) => e.message, 'message', contains('quota'))),
      );
    });
  });
}
