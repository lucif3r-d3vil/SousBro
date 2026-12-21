import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/cook/cook_timers.dart';
import 'package:sousbro/cook/cook_view.dart';
import 'package:sousbro/cook/timer_alarms.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/data/translation.dart';
import 'package:sousbro/providers.dart';
import 'package:sousbro/ui/cook/cook_mode_screen.dart';

class MockAlarms extends Mock implements TimerAlarms {}

final recipe = Recipe(
  id: 'r1',
  title: 'Masoor dal',
  servings: 4,
  language: 'en',
  ingredientGroups: const [
    IngredientGroup(
      items: [
        Ingredient(raw: '200 g masoor dal', quantity: 200, unit: 'g', item: 'masoor dal'),
        Ingredient(raw: 'Salt to taste', item: 'Salt', note: 'to taste'),
      ],
    ),
  ],
  steps: const [
    RecipeStep(text: 'Rinse the dal.'),
    RecipeStep(text: 'Pressure cook for 10–12 min.'),
    RecipeStep(text: 'Temper and serve.'),
  ],
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

final hindi = RecipeTranslation(
  lang: 'hi',
  title: 'मसूर दाल',
  groupNames: const [null],
  ingredients: const [
    [
      Ingredient(raw: '200 g मसूर दाल', quantity: 200, unit: 'g', item: 'मसूर दाल'),
      Ingredient(raw: 'नमक स्वादानुसार', item: 'नमक'),
    ],
  ],
  steps: const ['दाल धो लें।', 'प्रेशर कुकर में पकाएं।', 'तड़का लगाकर परोसें।'],
  sourceHash: 'x',
  promptVersion: '1',
  createdAt: DateTime.utc(2026),
);

void main() {
  setUpAll(() => registerFallbackValue(DateTime.utc(2000)));

  late MockAlarms alarms;
  late List<bool> screenOn;

  Future<void> pump(WidgetTester tester, {List<RecipeTranslation> translations = const [], bool exact = true}) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    alarms = MockAlarms();
    when(
      () => alarms.schedule(
        id: any(named: 'id'),
        endsAt: any(named: 'endsAt'),
        title: any(named: 'title'),
        text: any(named: 'text'),
        recipeId: any(named: 'recipeId'),
      ),
    ).thenAnswer((_) async {});
    when(() => alarms.cancel(any())).thenAnswer((_) async {});
    when(() => alarms.canScheduleExact()).thenAnswer((_) async => exact);
    when(() => alarms.openExactAlarmSettings()).thenAnswer((_) async {});
    when(() => alarms.requestNotificationPermission()).thenAnswer((_) async {});
    screenOn = [];
    final now = DateTime.utc(2026, 12, 21, 18);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          timerAlarmsProvider.overrideWithValue(alarms),
          clockProvider.overrideWithValue(() => now),
          keepScreenOnProvider.overrideWithValue((on) async => screenOn.add(on)),
          translationsProvider.overrideWith((ref, id) => Stream.value(translations)),
        ],
        child: MaterialApp(home: CookModeView(recipe: recipe)),
      ),
    );
    await tester.pump();
  }

  /// Unmounts the screen, which also stops the timer controller's wake-up.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  testWidgets('keeps the screen on while open', (tester) async {
    await pump(tester);
    expect(screenOn, [true]);
    await close(tester);
    expect(screenOn, [true, false]);
  });

  testWidgets('ingredients tick off, and the ticks survive switching tabs', (tester) async {
    await pump(tester);
    expect(find.text('200 g masoor dal'), findsOneWidget);
    await tester.tap(find.text('200 g masoor dal'));
    await tester.pump();
    expect(
      find.descendant(of: find.byKey(const ValueKey('ing-0-0')), matching: find.byIcon(Icons.check_circle)),
      findsOneWidget,
    );

    await tester.tap(find.text('Steps'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ingredients'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byKey(const ValueKey('ing-0-0')), matching: find.byIcon(Icons.check_circle)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byKey(const ValueKey('ing-0-1')), matching: find.byIcon(Icons.circle_outlined)),
      findsOneWidget,
    );
    await close(tester);
  });

  testWidgets('servings stepper and Metric/US scale the display only', (tester) async {
    await pump(tester);
    expect(find.text('Serves 4'), findsOneWidget);
    await tester.tap(find.byTooltip('More servings'));
    await tester.pump();
    expect(find.text('Serves 5'), findsOneWidget);
    expect(find.text('250 g masoor dal'), findsOneWidget);
    expect(find.text('Salt, to taste'), findsOneWidget);
    await tester.tap(find.text('US'));
    await tester.pump();
    expect(find.text('8¾ oz masoor dal'), findsOneWidget);
    expect(recipe.ingredientGroups.first.items.first.quantity, 200, reason: 'stored recipe untouched');
    await close(tester);
  });

  testWidgets('steps: one per screen with progress, Next/Back and swipe', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Steps'));
    await tester.pumpAndSettle();
    expect(find.text('Step 1 of 3'), findsOneWidget);
    expect(find.text('Rinse the dal.'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Step 2 of 3'), findsOneWidget);
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Step 1 of 3'), findsOneWidget);
    await tester.fling(find.text('Rinse the dal.'), const Offset(-400, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.text('Step 2 of 3'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Step 3 of 3'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a timer chip starts a timer at the range\'s lower bound; cancel cancels its alarm', (tester) async {
    await pump(tester, exact: false);
    await tester.tap(find.text('Steps'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ActionChip, '10–12 min'));
    await tester.pump();
    await tester.pump();

    expect(find.text('10:00'), findsOneWidget, reason: 'alerts at the lower bound');
    expect(find.textContaining('10–12 min · Step 2'), findsOneWidget);
    expect(find.text('10–12 min · running'), findsOneWidget);
    verify(
      () => alarms.schedule(
        id: any(named: 'id'),
        endsAt: DateTime.utc(2026, 12, 21, 18, 10),
        title: 'Timer done: 10–12 min',
        text: any(named: 'text'),
        recipeId: 'r1',
      ),
    ).called(1);

    // No exact alarms: the hint opens "Alarms & reminders".
    expect(find.byKey(const Key('exact-alarm-hint')), findsOneWidget);
    await tester.tap(find.text('Allow'));
    verify(() => alarms.openExactAlarmSettings()).called(1);

    await tester.tap(find.byTooltip('Cancel timer'));
    await tester.pump();
    expect(find.text('10:00'), findsNothing);
    verify(() => alarms.cancel(any())).called(1);
    await close(tester);
  });

  testWidgets('cooks from the translation, with timers from the original step', (tester) async {
    await pump(tester, translations: [hindi]);
    expect(find.text('200 g masoor dal'), findsOneWidget);
    await tester.tap(find.textContaining('Hindi'));
    await tester.pump();
    expect(find.text('200 g मसूर दाल'), findsOneWidget);
    await tester.tap(find.text('Steps'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('प्रेशर कुकर में पकाएं।'), findsOneWidget);
    expect(find.widgetWithText(ActionChip, '10–12 min'), findsOneWidget);
    await close(tester);
  });
}
