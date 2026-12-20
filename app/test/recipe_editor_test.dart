import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/data/db/database.dart';
import 'package:sousbro/data/image_store.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/data/recipe_actions.dart';
import 'package:sousbro/providers.dart';
import 'package:sousbro/ui/editor/recipe_draft.dart';
import 'package:sousbro/ui/editor/recipe_editor_screen.dart';

Recipe _imported({String method = 'llm'}) => Recipe(
  id: 'r-1',
  title: 'Jeera rice',
  servings: 2,
  ingredientGroups: const [
    IngredientGroup(
      items: [
        Ingredient(raw: '1 cup basmati rice', quantity: 1, unit: 'cup', item: 'basmati rice'),
        Ingredient(raw: '1 tsp cumin seeds', quantity: 1, unit: 'tsp', item: 'cumin seeds'),
      ],
    ),
  ],
  steps: const [
    RecipeStep(text: 'Rinse the rice.'),
    RecipeStep(text: 'Temper the cumin.', timerSec: 60),
  ],
  tags: const ['rice'],
  imageUrl: 'https://cook.example/jeera.jpg',
  sourceUrl: 'https://cook.example/jeera-rice',
  sourceAuthor: 'Cook Example',
  extractionMethod: method,
  createdAt: DateTime.utc(2026, 12, 1),
  updatedAt: DateTime.utc(2026, 12, 1),
);

void main() {
  late AppDatabase db;
  late Directory tmp;
  late ImageStore images;

  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    tmp = await Directory.systemTemp.createTemp('sousbro_editor');
    images = ImageStore(tmp);
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  group('draft round-trip', () {
    test('edit -> parse -> save -> reload keeps raw, re-parses edited lines only', () async {
      final original = _imported();
      await db.saveRecipe(original);
      final draft = RecipeDraft.fromRecipe((await db.getRecipe('r-1'))!);

      draft.title = '  Jeera rice (quick) ';
      draft.servings = '3';
      draft.groups.first.lines.first.text = '2-3 cups basmati rice, soaked';
      draft.groups.add(DraftGroup(name: 'Tadka', lines: [DraftLine('2 tbsp ghee'), DraftLine('   ')]));
      reorder(draft.steps, 1, 0);
      draft.steps.add(DraftStep(''));
      draft.tags.add('quick');
      draft.notes = 'Use aged rice.';
      draft.imagePath = 'mine.jpg';

      final now = DateTime.utc(2026, 12, 20, 9);
      await db.saveRecipe(draft.toRecipe(now));
      final r = (await db.getRecipe('r-1'))!;

      expect(r.title, 'Jeera rice (quick)');
      expect(r.servings, 3);
      final rice = r.ingredientGroups.first.items.first;
      expect(rice.raw, '2-3 cups basmati rice, soaked');
      expect(rice.quantity, 2);
      expect(rice.quantityMax, 3);
      expect(rice.unit, 'cup');
      expect(rice.item, 'basmati rice');
      expect(rice.note, 'soaked');
      expect(r.ingredientGroups.first.items[1].raw, '1 tsp cumin seeds', reason: 'untouched line kept');
      expect(r.ingredientGroups[1].name, 'Tadka');
      expect(r.ingredientGroups[1].items.single.unit, 'tbsp', reason: 'blank line dropped');
      expect(r.steps.map((s) => s.text), ['Temper the cumin.', 'Rinse the rice.'], reason: 'reordered, blank dropped');
      expect(r.steps.first.timerSec, 60, reason: 'timer travels with its step');
      expect(r.tags, ['rice', 'quick']);
      expect(r.notes, 'Use aged rice.');
      expect(r.imagePath, 'mine.jpg');
      expect(r.imageUrl, 'https://cook.example/jeera.jpg', reason: 'source image kept');
      expect(r.sourceUrl, 'https://cook.example/jeera-rice', reason: 'attribution kept');
      expect(r.sourceAuthor, 'Cook Example');
      expect(r.editedAt, now);
      expect(r.updatedAt, now);
      expect(r.createdAt, DateTime.utc(2026, 12, 1));
      expect(r.needsCheck, isFalse, reason: 'reviewed: the check banner goes away');
    });

    test('a line the parser cannot read keeps raw as item', () {
      final draft = RecipeDraft.fromRecipe(_imported())..groups.first.lines.first.text = 'a handful of love';
      final i = draft.toRecipe(DateTime.utc(2026)).ingredientGroups.first.items.first;
      expect(i.raw, 'a handful of love');
      expect(i.item, isNotEmpty);
    });

    test('duplicate gets a new id, its own photo copy, and keeps attribution', () async {
      final src = File('${tmp.path}/p.jpg')..writeAsBytesSync([1]);
      final photo = await images.add(src.path);
      final r = _imported().copyWith(imagePath: photo);
      await db.saveRecipe(r);
      final copy = await duplicateRecipe(db, images, r);
      expect(copy.id, isNot(r.id));
      expect(copy.title, 'Jeera rice (copy)');
      expect(copy.imagePath, isNot(photo));
      expect(images.file(copy.imagePath!).existsSync(), isTrue);
      expect((await db.getRecipe(copy.id))!.sourceUrl, r.sourceUrl);
      expect((await db.getRecipe(r.id)), isNotNull);
    });
  });

  group('review screen', () {
    Future<void> pump(WidgetTester tester, Recipe r, {required bool isNew, List<String>? log}) async {
      tester.view.physicalSize = const Size(900, 2400); // a phone-tall view, so fields are built
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [databaseProvider.overrideWithValue(db), imageStoreProvider.overrideWithValue(images)],
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => RecipeEditorScreen(
                          recipe: r,
                          isNew: isNew,
                          onSaved: (c, saved) {
                            log?.add('saved');
                            Navigator.of(c).pop();
                          },
                          onDiscard: (c) {
                            log?.add('discarded');
                            Navigator.of(c).pop();
                          },
                        ),
                      ),
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('AI import shows the check banner', (tester) async {
      await pump(tester, _imported(), isNew: true);
      expect(find.text('Review import'), findsOneWidget);
      expect(find.text('Check quantities, AI read this'), findsOneWidget);
    });

    testWidgets('schema import has no banner', (tester) async {
      await pump(tester, _imported(method: 'schema'), isNew: true);
      expect(find.text('Check quantities, AI read this'), findsNothing);
    });

    testWidgets('Save writes the edited recipe', (tester) async {
      final log = <String>[];
      await pump(tester, _imported(), isNew: true, log: log);
      await tester.enterText(find.widgetWithText(TextFormField, '1 cup basmati rice'), '250 g basmati rice');
      await tester.tap(find.byKey(const Key('editor-save')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
      expect(log, ['saved']);
      final r = (await tester.runAsync(() => db.getRecipe('r-1')))!;
      final rice = r.ingredientGroups.first.items.first;
      expect(rice.raw, '250 g basmati rice');
      expect(rice.quantity, 250);
      expect(rice.unit, 'g');
      expect(r.editedAt, isNotNull);
    });

    testWidgets('Discard on a fresh import saves nothing', (tester) async {
      final log = <String>[];
      await pump(tester, _imported(), isNew: true, log: log);
      await tester.enterText(find.byKey(const Key('editor-title')), 'Changed');
      await tester.tap(find.text('Discard').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Discard').last); // confirm dialog
      await tester.pumpAndSettle();
      expect(log, ['discarded']);
      expect(await tester.runAsync(() => db.getRecipe('r-1')), isNull);
    });

    testWidgets('Discard on a saved recipe leaves it as it was', (tester) async {
      await tester.runAsync(() => db.saveRecipe(_imported()));
      await pump(tester, _imported(), isNew: false);
      expect(find.text('Edit recipe'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('editor-title')), 'Changed');
      await tester.tap(find.byTooltip('Discard'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Discard').last);
      await tester.pumpAndSettle();
      final r = (await tester.runAsync(() => db.getRecipe('r-1')))!;
      expect(r.title, 'Jeera rice');
      expect(r.editedAt, isNull);
    });
  });
}
