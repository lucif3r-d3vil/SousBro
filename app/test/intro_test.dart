import 'dart:collection';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/import/llm/client.dart';
import 'package:sousbro/import/llm/intro.dart';
import 'package:sousbro/import/llm/prompts.dart';

/// Answers with [replies] in order (an [LlmError] is thrown), and records what it was sent.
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

final _t = DateTime.utc(2026, 12, 1);

Recipe _dal() => Recipe(
  id: 'dal',
  title: 'Dal tadka',
  servings: 4,
  cookMin: 30,
  ingredientGroups: [
    IngredientGroup(
      items: [
        parseLike('1 cup toor dal', 1, 'cup', 'toor dal'),
        parseLike('2 tbsp ghee', 2, 'tbsp', 'ghee'),
        parseLike('½ tsp haldi', 0.5, 'tsp', 'haldi'),
      ],
    ),
  ],
  steps: const [
    RecipeStep(text: 'Pressure cook the dal for 3 whistles.'),
    RecipeStep(text: 'Temper with ghee.'),
  ],
  createdAt: _t,
  updatedAt: _t,
);

Ingredient parseLike(String raw, double q, String unit, String item) =>
    Ingredient(raw: raw, quantity: q, unit: unit, item: item);

void main() {
  test('writes an intro and tips from the recipe as delimited data', () async {
    final llm = FakeChat([
      {
        'intro': 'Dal tadka is a homely lentil dish. The ghee tempering makes it.',
        'tips': ['Whisk the dal after 3 whistles for a creamy texture.', 'Let the ghee get hot before tempering.'],
      },
    ]);
    final intro = await writeIntro(llm, _dal(), now: _t, model: 'Gemini gemini-x');
    expect(intro.text, startsWith('Dal tadka'));
    expect(intro.tips, hasLength(2));
    expect(intro.promptVersion, introPromptVersion);
    expect(intro.model, 'Gemini gemini-x');
    expect(intro.createdAt, _t);

    final sent = llm.sent.single;
    expect(sent.first['content'], introSystemPrompt);
    final user = sent.last['content']!;
    expect(user, startsWith(recipeStart));
    expect(user.trim(), endsWith(recipeEnd));
    final data = jsonDecode(user.substring(recipeStart.length, user.lastIndexOf(recipeEnd))) as Map;
    expect(data['ingredients'], ['1 cup toor dal', '2 tbsp ghee', '½ tsp haldi']);
    expect(data['steps'], hasLength(2));
  });

  test('a tip with a number that is not in the recipe is dropped; the intro stays', () async {
    final notes = <String>[];
    final llm = FakeChat([
      {
        'intro': 'A comforting dal for weeknights.',
        'tips': ['Soak the dal 8 hours for softer texture.', 'Use 2 tbsp ghee, no less.', 'Add half a tsp more haldi.'],
      },
    ]);
    final intro = await writeIntro(llm, _dal(), now: _t, onNote: notes.add);
    expect(intro.tips, ['Use 2 tbsp ghee, no less.', 'Add half a tsp more haldi.']);
    expect(notes.single, contains('8 hours'));
    expect(llm.sent, hasLength(1), reason: 'a dropped tip is no reason to ask again');
  });

  test('every tip can be dropped: the intro is still kept', () async {
    final llm = FakeChat([
      {
        'intro': 'A comforting dal.',
        'tips': ['Soak it for 6 hours.'],
      },
    ]);
    final intro = await writeIntro(llm, _dal(), now: _t);
    expect(intro.tips, isEmpty);
  });

  test('numbers in the recipe are fine, in any spelling', () async {
    final llm = FakeChat([
      {
        'intro': 'Serves four, ready in about thirty minutes after three whistles. Uses ½ tsp haldi.',
        'tips': ['Two tbsp of ghee is plenty.'],
      },
    ]);
    final intro = await writeIntro(llm, _dal(), now: _t);
    expect(intro.tips, hasLength(1));
  });

  test('an intro with an invented number is sent back once, then refused', () async {
    final bad = {
      'intro': 'Bake at 180 C for a crisp top.',
      'tips': ['Stir well.'],
    };
    final llm = FakeChat([bad, bad]);
    await expectLater(
      writeIntro(llm, _dal(), now: _t),
      throwsA(isA<IntroError>().having((e) => e.message, 'message', contains('numbers that are not in the recipe'))),
    );
    expect(llm.sent, hasLength(2));
    expect(llm.sent.last.last['content'], contains('180'));
  });

  test('a fixed reply after the retry is accepted', () async {
    final llm = FakeChat([
      {'intro': 42, 'tips': []},
      {
        'intro': 'A comforting dal.',
        'tips': ['Stir well.'],
      },
    ]);
    final intro = await writeIntro(llm, _dal(), now: _t);
    expect(intro.text, 'A comforting dal.');
  });

  test('an AI error fails cleanly with the provider message', () async {
    final llm = FakeChat([const LlmError('quota exceeded')]);
    await expectLater(
      writeIntro(llm, _dal(), now: _t),
      throwsA(isA<IntroError>().having((e) => e.message, 'message', contains('quota exceeded'))),
    );
  });

  test('no provider with a key: needs a key, no AI call', () async {
    final writer = RecipeIntroWriter(loadChain: () async => null);
    expect(await writer.write(_dal()), isA<IntroNeedsKey>());
  });

  test('numbersIn reads digits, fractions, Devanagari digits and number words', () {
    expect(numbersIn('Soak 4 hours, add ½ cup, then १० min; two or three more'), {'4', '1/2', '10', '2', '3'});
    expect(numbersIn('1.5 kg or 1,5 kg'), {'1.5'});
  });
}
