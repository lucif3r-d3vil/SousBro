import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show CancelToken;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/askbro/bro_ai.dart';
import 'package:sousbro/data/db/database.dart';
import 'package:sousbro/data/image_store.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/import/llm/ai_chain.dart';
import 'package:sousbro/import/llm/client.dart';
import 'package:sousbro/settings/ai_settings.dart';
import 'package:sousbro/import/ingredients.dart';
import 'package:sousbro/providers.dart';
import 'package:sousbro/ui/askbro/ask_bro_screen.dart';

class _FakeLlm implements ChatJsonClient {
  _FakeLlm(this.replies);
  final List<String> replies;
  final calls = <List<Map<String, String>>>[];

  @override
  Future<String> chatJson(List<Map<String, String>> messages, {CancelToken? cancelToken}) async {
    calls.add(List.of(messages));
    return replies.removeAt(0);
  }
}

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  testWidgets('skipping every question still gives saved picks and the add-a-key card', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'pref_avoid': ['peanuts'],
    });
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    Recipe r(String id, String title, List<String> lines) => Recipe(
      id: id,
      title: title,
      ingredientGroups: [
        IngredientGroup(items: [for (final l in lines) parseIngredient(l)]),
      ],
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );
    await tester.runAsync(() async {
      await db.saveRecipe(r('a', 'Palak paneer', ['200 g paneer']));
      await db.saveRecipe(r('b', 'Peanut chikki', ['1 cup shengdana']));
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          databaseProvider.overrideWithValue(db),
          broAiProvider.overrideWithValue(BroAi(loadChain: () async => null)),
        ],
        child: const MaterialApp(home: AskBroScreen()),
      ),
    );
    await tester.tap(find.byKey(const Key('ask-start')));
    await tester.pump();
    for (var i = 0; i < 9; i++) {
      await tester.ensureVisible(find.byKey(const Key('skip')));
      await tester.tap(find.byKey(const Key('skip')));
      await tester.pump();
    }
    // Skipping the avoid question keeps the saved allergy.
    expect(find.text('Skip · using your usual: peanuts'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('From your recipes'), findsOneWidget);
    expect(find.text('Palak paneer'), findsOneWidget);
    expect(find.text('Peanut chikki'), findsNothing);
    expect(find.byKey(const Key('ideas-need-key')), findsOneWidget);
  });

  testWidgets('answer everything, then a tapped idea is written, reviewed and saved as AI-created', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final tmp = Directory.systemTemp.createTempSync('sousbro_askbro');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final llm = _FakeLlm([
      jsonEncode({
        'ideas': [
          {'title': 'Paneer bhurji', 'line': 'Scrambled spiced paneer.', 'why': 'Quick, spicy and veg'},
        ],
      }),
      jsonEncode({
        'title': 'Paneer bhurji',
        'description': 'Soft, spicy scrambled paneer.',
        'servings': 3,
        'prep_min': 5,
        'cook_min': 10,
        'total_min': 15,
        'ingredient_groups': [
          {
            'name': null,
            'items': ['200 g paneer, crumbled', '1 tomato, chopped', '1 tsp oil'],
          },
        ],
        'steps': ['Heat the oil.', 'Add tomato, then paneer.'],
        'tags': [],
        'cuisine': 'Indian',
        'meal_type': 'dinner',
        'diet': [],
        'author': null,
        'language': null,
        'notes': null,
      }),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          databaseProvider.overrideWithValue(db),
          imageStoreProvider.overrideWithValue(ImageStore(tmp)),
          broAiProvider.overrideWithValue(
            BroAi(
              loadChain: () async =>
                  AiChain.single(const AiConfig(baseUrl: 'https://ai.example/v1', model: 'm', apiKey: 'k')),
              llmFactory: (_, _) => llm,
            ),
          ),
        ],
        child: const MaterialApp(home: AskBroScreen()),
      ),
    );
    Future<void> tapText(String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.tap(find.text(text));
      await tester.pump();
    }

    Future<void> tapKey(String key) async {
      await tester.ensureVisible(find.byKey(Key(key)));
      await tester.tap(find.byKey(Key(key)));
      await tester.pump();
    }

    Future<void> settle() async {
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 300));
      }
    }

    await tapKey('ask-start');
    await tapText('🍲 Comfort food');
    await tapText('Veg');
    await tapText('🌶️ Spicy');
    await tapText('≤ 30 min');
    await tapText('Dinner');
    await tapKey('next'); // 2 people
    await tapKey('skip'); // cuisine
    await tester.enterText(find.byKey(const Key('avoid-field')), 'peanuts');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tapKey('remember');
    await tapKey('next');
    await tester.enterText(find.byKey(const Key('fridge-field')), 'paneer');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tapKey('next'); // "Show me"
    await settle();

    expect(prefs.getString('pref_diet'), 'veg');
    expect(prefs.getStringList('pref_avoid'), ['peanuts']);
    final ask = llm.calls.single.last['content']!;
    expect(ask, allOf(contains('"never_use":["peanuts"]'), contains('"ingredients_on_hand":["paneer"]')));
    expect(find.text('Paneer bhurji'), findsOneWidget);

    await tapKey('save-Paneer bhurji');
    await settle();
    expect(find.byKey(const Key('ai-created-banner')), findsOneWidget);
    expect(find.text("Review Bro's recipe"), findsOneWidget);
    await tester.tap(find.byKey(const Key('editor-save')));
    await settle();

    final saved = (await tester.runAsync(db.activeRecipes))!;
    expect(saved, hasLength(1));
    final r = saved.single;
    expect(r.extractionMethod, 'ai_generated');
    expect(r.sourceUrl, isNull);
    expect(r.sourcePlatform, 'sousbro-ai');
    expect(r.editedAt, isNull, reason: 'the first save keeps "not tested"');
    expect(r.needsCheck, isTrue);
    expect(find.text('Saved'), findsOneWidget);
  });
}
