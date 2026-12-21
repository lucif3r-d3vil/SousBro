import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../cook/cook_timers.dart' show clockProvider;
import '../data/db/plan_queries.dart';
import '../grocery/grocery_list.dart';
import '../grocery/pantry.dart';
import '../providers.dart';
import 'meal_plan.dart';
import 'plan_dates.dart';

/// Entries of the week starting on the Monday [mondayKey] (`yyyy-MM-dd`).
final planWeekProvider = StreamProvider.autoDispose.family<List<PlanEntry>, String>((ref, mondayKey) {
  final monday = parseDayKey(mondayKey);
  return ref.watch(databaseProvider).watchPlan(mondayKey, dayKey(monday.add(const Duration(days: 6))));
});

/// Today's date (tests set the clock).
final todayProvider = Provider<DateTime>((ref) => dateOnly(ref.watch(clockProvider)()));

final groceryProvider = StreamProvider.autoDispose<List<GroceryItem>>(
  (ref) => ref.watch(databaseProvider).watchGrocery(),
);

final pantryStoreProvider = Provider<PantryStore>((ref) => PantryStore(ref.watch(sharedPrefsProvider)));
