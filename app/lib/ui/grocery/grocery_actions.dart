import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/db/plan_queries.dart';
import '../../grocery/grocery_list.dart';
import '../../plan/plan_dates.dart';
import '../../plan/plan_providers.dart';
import '../../providers.dart';
import '../plan/plan_dialogs.dart';

/// Builds the list from [inputs] and replaces the generated items (manual items and ticks of
/// items still on the list stay). Returns how many items it made.
Future<int> generateGroceries(WidgetRef ref, List<GroceryInput> inputs) async {
  final db = ref.read(databaseProvider);
  final items = buildGroceryList(
    inputs,
    pantry: ref.read(pantryStoreProvider).staples,
    overrides: await db.aisleOverrideMap(),
  );
  await db.replaceGenerated(items);
  return items.length;
}

Future<void> _done(BuildContext context, int count, String from, {bool open = false}) async {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(count == 0 ? 'No ingredients to buy from $from.' : 'Grocery list: $count items from $from.'),
    ),
  );
  if (open && count > 0) context.go('/groceries');
}

Future<void> generateFromDays(
  BuildContext context,
  WidgetRef ref,
  DateTime from,
  DateTime to,
  String label, {
  bool open = false,
}) async {
  final inputs = await ref.read(databaseProvider).groceryInputsForPlan(dayKey(from), dayKey(to));
  if (inputs.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No recipes planned for $label.')));
    }
    return;
  }
  final count = await generateGroceries(ref, inputs);
  if (context.mounted) await _done(context, count, label, open: open);
}

Future<void> generateGroceriesForWeek(BuildContext context, WidgetRef ref, DateTime monday) =>
    generateFromDays(context, ref, monday, monday.add(const Duration(days: 6)), weekLabel(monday), open: true);

/// "This week", "Choose dates" or "Choose recipes".
Future<void> showGenerateSheet(BuildContext context, WidgetRef ref) async {
  final choice = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const ListTile(
            title: Text('Make a grocery list from'),
            subtitle: Text('Replaces the generated items. Items you added and ticks stay.'),
          ),
          ListTile(
            leading: const Icon(Icons.view_week_outlined),
            title: const Text("This week's plan"),
            onTap: () => Navigator.pop(c, 'week'),
          ),
          ListTile(
            leading: const Icon(Icons.date_range_outlined),
            title: const Text('Planned meals between dates'),
            onTap: () => Navigator.pop(c, 'range'),
          ),
          ListTile(
            leading: const Icon(Icons.checklist),
            title: const Text('Recipes I choose'),
            onTap: () => Navigator.pop(c, 'recipes'),
          ),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted) return;
  final today = ref.read(todayProvider);
  switch (choice) {
    case 'week':
      final monday = weekStart(today);
      await generateFromDays(context, ref, monday, monday.add(const Duration(days: 6)), 'this week');
    case 'range':
      final range = await showDateRangePicker(
        context: context,
        firstDate: today.subtract(const Duration(days: 365)),
        lastDate: today.add(const Duration(days: 365)),
        initialDateRange: DateTimeRange(start: today, end: today.add(const Duration(days: 6))),
      );
      if (range == null || !context.mounted) return;
      final from = dateOnly(range.start), to = dateOnly(range.end);
      await generateFromDays(context, ref, from, to, '${shortDate(from)} – ${shortDate(to)}');
    case 'recipes':
      final picked = await showRecipePicker(context, multi: true);
      if (picked == null || picked.isEmpty || !context.mounted) return;
      final db = ref.read(databaseProvider);
      final inputs = [
        for (final s in picked)
          if (await db.getRecipe(s.id) case final r?) GroceryInput(r),
      ];
      final count = await generateGroceries(ref, inputs);
      if (context.mounted) {
        await _done(context, count, picked.length == 1 ? picked.single.title : '${picked.length} recipes');
      }
  }
}
