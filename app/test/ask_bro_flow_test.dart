import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/askbro/bro_ai.dart';
import 'package:sousbro/data/db/database.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/import/ingredients.dart';
import 'package:sousbro/providers.dart';
import 'package:sousbro/ui/askbro/ask_bro_screen.dart';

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
      ingredientGroups: [IngredientGroup(items: [for (final l in lines) parseIngredient(l)])],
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
}
