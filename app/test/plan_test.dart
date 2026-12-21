import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/cook/cook_timers.dart' show clockProvider;
import 'package:sousbro/data/db/database.dart';
import 'package:sousbro/data/db/plan_queries.dart';
import 'package:sousbro/plan/meal_plan.dart';
import 'package:sousbro/plan/plan_dates.dart';
import 'package:sousbro/providers.dart';
import 'package:sousbro/ui/plan/plan_screen.dart';

void main() {
  group('week navigation', () {
    // Monday 21 Dec 2026.
    final wed = DateTime(2026, 12, 23, 18, 30);

    test('weeks start on Monday; Sunday belongs to the week before', () {
      expect(weekStart(wed), DateTime.utc(2026, 12, 21));
      expect(weekStart(DateTime(2026, 12, 27, 23, 59)), DateTime.utc(2026, 12, 21));
      expect(weekStart(DateTime(2026, 12, 28)), DateTime.utc(2026, 12, 28));
      expect(weekDays(weekStart(wed)).map(dayKey), [
        '2026-12-21', '2026-12-22', '2026-12-23', '2026-12-24', '2026-12-25', '2026-12-26', '2026-12-27', //
      ]);
    });

    test('swiping moves a whole week, across months and years', () {
      expect(dayKey(weekAt(wed, 1)), '2026-12-28');
      expect(dayKey(weekAt(wed, 2)), '2027-01-04');
      expect(dayKey(weekAt(wed, -1)), '2026-12-14');
      expect(dayKey(weekAt(wed, -52)), '2025-12-22');
    });

    test('DST changes do not shift days', () {
      // Europe springs forward on 29 Mar 2026; dates are UTC midnights, so no 23-hour days.
      final monday = weekStart(DateTime(2026, 3, 25));
      expect(weekDays(monday).map(dayKey).last, '2026-03-29');
      expect(dayKey(weekAt(DateTime(2026, 3, 25), 1)), '2026-03-30');
    });

    test('titles and labels', () {
      final today = DateTime.utc(2026, 12, 23);
      expect(weekTitle(today, weekAt(today, 0)), 'This week');
      expect(weekTitle(today, weekAt(today, 1)), 'Next week');
      expect(weekTitle(today, weekAt(today, -1)), 'Last week');
      expect(weekTitle(today, weekAt(today, 2)), '4–10 Jan');
      expect(weekLabel(weekAt(today, 0)), '21–27 Dec');
      expect(weekLabel(weekAt(today, 1)), '28 Dec – 3 Jan');
      expect(parseDayKey('2026-12-21'), DateTime.utc(2026, 12, 21));
    });
  });

  late AppDatabase db;
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  testWidgets('plan screen: arrows and swipes change the week; entries show on their day', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.runAsync(() async {
      await db.addPlanEntry(day: '2026-12-23', slot: MealSlot.dinner, note: 'Eat out');
      await db.addPlanEntry(day: '2026-12-29', slot: MealSlot.lunch, note: 'Leftovers');
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          databaseProvider.overrideWithValue(db),
          clockProvider.overrideWithValue(() => DateTime(2026, 12, 23, 9)),
        ],
        child: const MaterialApp(home: PlanScreen()),
      ),
    );
    Future<void> settle() async {
      // Drift streams answer on real async; the page animation needs frames.
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 400));
      }
    }

    String title() => tester.widget<Text>(find.byKey(const Key('week-title'))).data!;

    await settle();
    expect(title(), 'This week');
    expect(find.text('21–27 Dec'), findsOneWidget);
    expect(find.text('Eat out'), findsOneWidget);

    await tester.tap(find.byKey(const Key('next-week')));
    await settle();
    expect(title(), 'Next week');
    expect(find.text('Leftovers'), findsOneWidget);
    expect(find.text('Eat out'), findsNothing);

    await tester.fling(find.byType(PageView), const Offset(600, 0), 2000); // swipe right: back a week
    await settle();
    expect(title(), 'This week');

    await tester.tap(find.byKey(const Key('prev-week')));
    await settle();
    expect(title(), 'Last week');
    await tester.tap(find.text('Today'));
    await settle();
    expect(title(), 'This week');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
