import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/data/db/database.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/data/translation.dart';
import 'package:sousbro/import/auto_translate.dart';
import 'package:sousbro/import/import_inbox.dart';
import 'package:sousbro/import/import_service.dart';
import 'package:sousbro/import/llm/ai_chain.dart';
import 'package:sousbro/import/llm/client.dart';
import 'package:sousbro/import/llm/prompts.dart';
import 'package:sousbro/import/llm/retry.dart';
import 'package:sousbro/import/llm/translate.dart';
import 'package:sousbro/import/web.dart';
import 'package:sousbro/import/worker/import_queue.dart';
import 'package:sousbro/providers.dart';
import 'package:sousbro/settings/ai_settings.dart';
import 'package:sousbro/ui/recipe_detail_screen.dart';

import 'helpers/fake_http.dart';
import 'import_queue_test.dart' show FakeHost;

final _t = DateTime.utc(2026, 12, 1);
final hindi = languageFor('hi')!;

Recipe paneerTikka() => Recipe(
  id: 'r1',
  title: 'Paneer tikka',
  description: 'Smoky grilled paneer.',
  servings: 4,
  language: 'en',
  ingredientGroups: const [
    IngredientGroup(
      name: 'Marinade',
      items: [
        Ingredient(
          raw: '2-3 cloves garlic, minced',
          quantity: 2,
          quantityMax: 3,
          unit: 'clove',
          item: 'garlic',
          note: 'minced',
        ),
        Ingredient(raw: '1 cup hung curd', quantity: 1, unit: 'cup', item: 'hung curd'),
      ],
    ),
    IngredientGroup(
      items: [
        Ingredient(raw: '200g paneer, cubed', quantity: 200, unit: 'g', item: 'paneer', note: 'cubed'),
        Ingredient(raw: 'Salt to taste', item: 'Salt to taste'),
      ],
    ),
  ],
  steps: const [
    RecipeStep(text: 'Marinate for 30 minutes.', timerSec: 1800),
    RecipeStep(text: 'Grill.'),
  ],
  notes: 'Best fresh.',
  sourceUrl: 'https://spice.example/paneer-tikka',
  sourceAuthor: '@spice',
  createdAt: _t,
  updatedAt: _t,
);

Map<String, Object?> hindiReply() => {
  'title': 'पनीर टिक्का',
  'description': 'धुएँदार ग्रिल्ड पनीर।',
  'notes': 'ताज़ा सबसे अच्छा।',
  'groups': ['मैरिनेड', null],
  'ingredients': [
    {'item': 'लहसुन', 'note': 'बारीक कटा'},
    {'item': 'हंग कर्ड', 'note': null},
    {'item': 'पनीर', 'note': 'टुकड़ों में'},
    {'item': 'स्वादानुसार नमक', 'note': null},
  ],
  'steps': ['30 मिनट के लिए मैरिनेट करें।', 'ग्रिल करें।'],
};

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

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  group('translateRecipe', () {
    test('translates text only: quantities, units and timers stay; lines are parsed again', () async {
      final llm = FakeChat([hindiReply()]);
      final t = await translateRecipe(llm, paneerTikka(), hindi, now: _t);
      final original = paneerTikka();

      expect(t.lang, 'hi');
      expect(t.title, 'पनीर टिक्का');
      expect(t.promptVersion, translatePromptVersion);
      for (final (gi, g) in original.ingredientGroups.indexed) {
        for (final (ii, i) in g.items.indexed) {
          final tr = t.ingredients[gi][ii];
          expect((tr.quantity, tr.quantityMax, tr.unit), (i.quantity, i.quantityMax, i.unit), reason: i.raw);
        }
      }
      final garlic = t.ingredients[0][0];
      expect((garlic.item, garlic.note, garlic.raw), ('लहसुन', 'बारीक कटा', '2-3 clove लहसुन, बारीक कटा'));
      final salt = t.ingredients[1][1];
      expect((salt.quantity, salt.unit, salt.item, salt.raw), (null, null, 'स्वादानुसार नमक', 'स्वादानुसार नमक'));

      final shown = t.applyTo(original);
      expect(shown.steps.map((s) => s.timerSec), [1800, null]);
      expect(shown.servings, 4);
      expect(shown.ingredientGroups.map((g) => g.name), ['मैरिनेड', null]);
      expect((shown.sourceUrl, shown.sourceAuthor), (original.sourceUrl, original.sourceAuthor));

      // The model never sees quantities or units, and the text is between the delimiters.
      final user = llm.sent.single[1]['content']!;
      expect(user, startsWith(recipeStart));
      expect(user, isNot(contains('"quantity"')));
      expect(user, isNot(contains('"unit"')));
      expect(llm.sent.single[0]['content'], contains('into Hindi'));
    });

    test('a quantity the model sneaks into an item does not change the amount', () {
      final i = rebuildIngredient(paneerTikka().ingredientGroups[1].items[0], '500 ग्राम पनीर', null);
      expect((i.quantity, i.unit), (200, 'g'));
    });

    test('invalid JSON shape: one retry with the errors, then it works', () async {
      final bad = hindiReply()..['steps'] = ['only one'];
      final llm = FakeChat([bad, hindiReply()]);
      final t = await translateRecipe(llm, paneerTikka(), hindi);
      expect(t.steps, hasLength(2));
      expect(llm.sent, hasLength(2));
      expect(llm.sent[1].last['content'], contains('"steps" must have exactly 2 entries'));
    });

    test('invalid twice, or not JSON: a clean error', () async {
      await expectLater(
        translateRecipe(FakeChat(['not json', '{"title": ""}']), paneerTikka(), hindi),
        throwsA(isA<TranslateError>().having((e) => e.message, 'message', contains('invalid after a retry'))),
      );
    });
  });

  group('RecipeTranslator', () {
    test('uses the AI chain: retries, then the next provider; the key never reaches Details', () async {
      final gemini = FakeChat([const LlmError('busy', statusCode: 503), const LlmError('busy', statusCode: 503)]);
      final router = FakeChat([hindiReply()]);
      final translator = RecipeTranslator(
        loadChain: () async => const AiChain(
          providers: [
            AiConfig(baseUrl: 'https://g.example', model: 'gemini-x', apiKey: 'SECRET-G', provider: AiProvider.gemini),
            AiConfig(
              baseUrl: 'https://o.example',
              model: 'm:free',
              apiKey: 'SECRET-O',
              provider: AiProvider.openRouter,
            ),
          ],
          selected: AiProvider.gemini,
        ),
        llmFactory: (c, trace) => c.provider == AiProvider.gemini ? gemini : router,
        retrier: Retrier(policy: const RetryPolicy(maxTries: 2), sleep: (_) async {}),
      );
      final out = await translator.translate(paneerTikka(), hindi);
      expect(out, isA<Translated>());
      final log = (out as Translated).log.compose(null);
      expect(log, contains('attempt Gemini gemini-x: failed (HTTP 503)'));
      expect(log, contains('attempt OpenRouter m:free: answered'));
      expect(log, isNot(contains('SECRET')));
    });

    test('a paid OpenRouter fallback is skipped (cost rule) and the error is clean', () async {
      final translator = RecipeTranslator(
        loadChain: () async => const AiChain(
          providers: [
            AiConfig(
              baseUrl: 'https://g.example',
              model: 'gemini-x',
              apiKey: 'key-gemini-123',
              provider: AiProvider.gemini,
            ),
            AiConfig(
              baseUrl: 'https://o.example',
              model: 'paid/model',
              apiKey: 'key-router-456',
              provider: AiProvider.openRouter,
            ),
          ],
          selected: AiProvider.gemini,
        ),
        llmFactory: (c, _) => FakeChat([const LlmError('bad request', statusCode: 400)]),
        retrier: Retrier(policy: RetryPolicy.once),
        catalogDio: fakeDio(
          FakeAdapter({
            'https://openrouter.ai/api/v1/models': (_) => ResponseBody.fromString(
              jsonEncode({'data': []}),
              200,
              headers: {
                Headers.contentTypeHeader: ['application/json'],
              },
            ),
          }),
        ),
      );
      final out = await translator.translate(paneerTikka(), hindi);
      expect(out, isA<TranslateFailed>());
      expect((out as TranslateFailed).detail, contains('attempt OpenRouter paid/model: skipped: paid model'));
    });

    test('no key: needs a key, no AI calls', () async {
      final out = await RecipeTranslator(loadChain: () async => null).translate(paneerTikka(), hindi);
      expect(out, isA<TranslateNeedsKey>());
    });
  });

  group('storage and search', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    Future<List<String>> search(String q) async => [for (final r in await db.watchRecipes(query: q).first) r.id];

    test('the original is never overwritten; search finds both languages, once each', () async {
      final original = paneerTikka();
      await db.saveRecipe(original);
      final t = await translateRecipe(FakeChat([hindiReply()]), original, hindi);
      await db.saveTranslation(original.id, t);

      final stored = (await db.getRecipe(original.id))!;
      expect(stored.title, 'Paneer tikka');
      expect(jsonEncode(stored.toJson()), jsonEncode(original.toJson()));
      expect((await db.getTranslations(original.id)).single.title, 'पनीर टिक्का');

      expect(await search('paneer'), ['r1']);
      expect(await search('पनीर'), ['r1']);
      expect(await search('लहसुन'), ['r1']);

      // Editing the recipe keeps its translation searchable, and marks it stale.
      final edited = original.copyWith(title: 'Paneer tikka (oven)');
      await db.saveRecipe(edited);
      expect(await search('पनीर'), ['r1']);
      expect((await db.getTranslations('r1')).single.isStaleFor(edited), isTrue);
      expect(t.isStaleFor(original), isFalse);

      await db.deleteTranslation('r1', 'hi');
      expect(await search('पनीर'), isEmpty);
      expect(await search('paneer'), ['r1']);
    });

    test('purging a deleted recipe deletes its translations', () async {
      await db.saveRecipe(paneerTikka());
      await db.saveTranslation('r1', await translateRecipe(FakeChat([hindiReply()]), paneerTikka(), hindi));
      await db.setDeleted('r1', _t);
      await db.purgeDeleted(_t.add(const Duration(days: 31)));
      expect(await db.getTranslations('r1'), isEmpty);
      expect(await search('पनीर'), isEmpty);
    });
  });

  group('recipe page toggle', () {
    late RecipeTranslation hi;
    setUpAll(() async => hi = await translateRecipe(FakeChat([hindiReply()]), paneerTikka(), hindi));

    Future<void> pump(WidgetTester tester, {Map<String, Object> prefs = const {}}) async {
      SharedPreferences.setMockInitialValues(prefs);
      final sp = await SharedPreferences.getInstance();
      await tester.binding.setSurfaceSize(const Size(800, 2400)); // the whole recipe on screen
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPrefsProvider.overrideWithValue(sp),
            recipeProvider.overrideWith((ref, id) async => paneerTikka()),
            translationsProvider.overrideWith((ref, id) => Stream.value([hi])),
          ],
          child: const MaterialApp(home: RecipeDetailScreen(recipeId: 'r1')),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('Original / Hindi switches the text; quantities stay', (tester) async {
      await pump(tester);
      expect(find.text('Paneer tikka'), findsOneWidget);
      expect(find.text('Original (English)'), findsOneWidget);

      await tester.tap(find.text('Hindi'));
      await tester.pumpAndSettle();
      expect(find.text('पनीर टिक्का'), findsOneWidget);
      expect(find.text('Paneer tikka'), findsNothing);
      expect(find.textContaining('2–3 clove लहसुन'), findsOneWidget);
      expect(find.textContaining('200 g पनीर'), findsOneWidget);

      await tester.tap(find.text('Original (English)'));
      await tester.pumpAndSettle();
      expect(find.text('Paneer tikka'), findsOneWidget);
    });

    testWidgets('opens on the auto-translate language when there is a translation in it', (tester) async {
      await pump(tester, prefs: {'auto_translate_language': 'hi'});
      expect(find.text('पनीर टिक्का'), findsOneWidget);
    });
  });

  group('auto-translate', () {
    late Directory tmp;
    late ImportInbox inbox;
    late FakeHost host;
    late List<Recipe> saved;
    late Map<String, RecipeTranslation> savedTranslations;
    const url = 'https://greenbowl.example/fried-rice';

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('sousbro-translate-test-');
      inbox = ImportInbox(Directory('${tmp.path}/inbox'));
      host = FakeHost();
      saved = [];
      savedTranslations = {};
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    ImportQueue queue(AutoTranslate? auto) => ImportQueue(
      service: ImportService(
        web: WebImporter(dio: fakeDio(FakeAdapter({url: html(fixture('greenbowl_fried_rice.html'))}))),
        loadAi: () async => null,
      ),
      inbox: inbox,
      saveRecipe: (r) async => saved.add(r),
      saveTranslation: (id, t) async => savedTranslations[id] = t,
      host: host,
      autoTranslate: auto,
    );

    RecipeTranslation fakeTranslation(Recipe r) => RecipeTranslation(
      lang: 'hi',
      title: 'हिंदी ${r.title}',
      groupNames: [for (final g in r.ingredientGroups) g.name],
      ingredients: [for (final g in r.ingredientGroups) g.items],
      steps: [for (final s in r.steps) s.text],
      sourceHash: translationSourceHash(r),
      promptVersion: translatePromptVersion,
      createdAt: _t,
    );

    Future<void> run(ImportQueue q, ImportSource source) async {
      final idle = host.nextIdle;
      q.enqueue(ImportJob(id: 'a', url: url, source: source));
      await idle;
    }

    test('shared import: saved, and its translation stored next to it', () async {
      final stages = <String>[];
      await run(
        queue((r, _, onStage) async {
          onStage('translating to Hindi');
          stages.add('called');
          return AutoTranslation(translation: fakeTranslation(r));
        }),
        ImportSource.share,
      );
      expect(saved.single.title, isNot(startsWith('हिंदी')), reason: 'the original is saved as is');
      expect(savedTranslations[saved.single.id]!.title, 'हिंदी ${saved.single.title}');
      final e = (await inbox.get('a'))!;
      expect((e.ok, e.message), (true, null));
      expect(stages, ['called']);
    });

    test('pasted import: the draft carries its translation until review saves it', () async {
      await run(queue((r, _, _) async => AutoTranslation(translation: fakeTranslation(r))), ImportSource.paste);
      final e = (await inbox.get('a'))!;
      expect(e.awaitingReview, isTrue);
      expect(e.translation!.title, 'हिंदी ${e.recipe!.title}');
      expect(savedTranslations, isEmpty);
      // round trip through the inbox file
      expect(InboxEntry.fromJson(jsonDecode(jsonEncode(e.toJson())) as Map<String, dynamic>).translation!.lang, 'hi');
    });

    test('a failed translation never fails the import: the note goes to the entry, with Details', () async {
      await run(
        queue((_, _, _) async => const AutoTranslation(message: "Couldn't translate", detail: 'AI calls:\nx')),
        ImportSource.share,
      );
      final e = (await inbox.get('a'))!;
      expect((e.ok, e.savedRecipeId != null, e.message, e.detail), (true, true, "Couldn't translate", 'AI calls:\nx'));
      expect(saved, hasLength(1));
    });

    test('a throwing translator is caught the same way', () async {
      await run(queue((_, _, _) async => throw StateError('boom')), ImportSource.share);
      final e = (await inbox.get('a'))!;
      expect((e.ok, e.message), (true, "Couldn't translate this recipe."));
    });

    test('autoTranslateWith: off, same language, or translated with the chain', () async {
      final llm = FakeChat([hindiReply()]);
      final translator = RecipeTranslator(
        loadChain: () async => AiChain.single(const AiConfig(baseUrl: 'https://x.example', model: 'm', apiKey: 'k')),
        llmFactory: (_, _) => llm,
      );
      final token = CancelToken();
      void noStage(String _) {}

      expect(await autoTranslateWith(translator, () async => null)(paneerTikka(), token, noStage), isNull);
      final alreadyHindi = paneerTikka().copyWith(language: 'hi-IN');
      expect(await autoTranslateWith(translator, () async => 'hi')(alreadyHindi, token, noStage), isNull);
      expect(llm.sent, isEmpty);

      final out = await autoTranslateWith(translator, () async => 'hi')(paneerTikka(), token, noStage);
      expect(out!.translation!.title, 'पनीर टिक्का');
      expect(out.translation!.ingredients[1][0].quantity, 200);
    });

    test('the setting is stored and read fresh', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AiSettingsStore(await SharedPreferences.getInstance());
      expect(await store.loadAutoTranslateLanguage(), isNull);
      await store.setAutoTranslateLanguage('mr');
      expect(await store.loadAutoTranslateLanguage(), 'mr');
      await store.setAutoTranslateLanguage(null);
      expect(store.autoTranslateLanguage, isNull);
    });
  });
}
