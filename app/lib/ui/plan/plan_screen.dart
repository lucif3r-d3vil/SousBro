import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/db/plan_queries.dart';
import '../../nutrition/nutrition_providers.dart';
import '../../nutrition/plan_nutrition.dart';
import '../../plan/meal_plan.dart';
import '../../plan/plan_dates.dart';
import '../../plan/plan_providers.dart';
import '../../providers.dart';
import '../grocery/grocery_actions.dart';
import '../nutrition_ui.dart';
import 'plan_dialogs.dart';

/// Pages around "now": page [_origin] is this week.
const _origin = 10000;

/// The week planner: Monday to Sunday, swipe between weeks.
class PlanScreen extends ConsumerStatefulWidget {
  const PlanScreen({super.key});

  @override
  ConsumerState<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends ConsumerState<PlanScreen> {
  final _pages = PageController(initialPage: _origin);
  int _offset = 0;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _go(int offset) =>
      _pages.animateToPage(_origin + offset, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);

  Future<void> _clearWeek(DateTime monday) async {
    final ok = await confirm(
      context,
      title: 'Clear this week?',
      body: 'Every meal planned for ${weekLabel(monday)} will be removed.',
      action: 'Clear week',
    );
    if (ok != true) return;
    await ref.read(databaseProvider).clearPlan(dayKey(monday), dayKey(monday.add(const Duration(days: 6))));
  }

  @override
  Widget build(BuildContext context) {
    final today = ref.watch(todayProvider);
    final monday = weekAt(today, _offset);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(weekTitle(today, monday), key: const Key('week-title')),
            Text(weekLabel(monday), style: theme.textTheme.bodySmall),
          ],
        ),
        actions: [
          IconButton(
            key: const Key('prev-week'),
            tooltip: 'Previous week',
            icon: const Icon(Icons.chevron_left),
            onPressed: () => _go(_offset - 1),
          ),
          if (_offset != 0) TextButton(onPressed: () => _go(0), child: const Text('Today')),
          IconButton(
            key: const Key('next-week'),
            tooltip: 'Next week',
            icon: const Icon(Icons.chevron_right),
            onPressed: () => _go(_offset + 1),
          ),
          PopupMenuButton<String>(
            onSelected: (v) => switch (v) {
              'groceries' => generateGroceriesForWeek(context, ref, monday),
              _ => _clearWeek(monday),
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'groceries', child: Text('Grocery list for this week')),
              PopupMenuItem(value: 'clear', child: Text('Clear week')),
            ],
          ),
        ],
      ),
      body: PageView.builder(
        controller: _pages,
        onPageChanged: (page) => setState(() => _offset = page - _origin),
        itemBuilder: (context, page) => _WeekPage(monday: weekAt(today, page - _origin), today: today),
      ),
    );
  }
}

Future<bool?> confirm(BuildContext context, {required String title, required String body, required String action}) =>
    showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(action)),
        ],
      ),
    );

class _WeekPage extends ConsumerWidget {
  const _WeekPage({required this.monday, required this.today});
  final DateTime monday;
  final DateTime today;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = ref.watch(planWeekProvider(dayKey(monday)));
    return entries.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text("Couldn't load the plan: $e")),
      data: (list) => ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: [
          for (final day in weekDays(monday))
            _DayCard(
              day: day,
              isToday: day == today,
              entries: [
                for (final e in list)
                  if (e.day == dayKey(day)) e,
              ],
            ),
        ],
      ),
    );
  }
}

class _DayCard extends ConsumerWidget {
  const _DayCard({required this.day, required this.isToday, required this.entries});
  final DateTime day;
  final bool isToday;
  final List<PlanEntry> entries;

  Future<void> _add(BuildContext context, WidgetRef ref, MealSlot slot) async {
    final kind = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.menu_book_outlined),
              title: const Text('A recipe'),
              onTap: () => Navigator.pop(c, 'recipe'),
            ),
            ListTile(
              leading: const Icon(Icons.notes),
              title: const Text('A note (leftovers, eat out…)'),
              onTap: () => Navigator.pop(c, 'note'),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted || kind == null) return;
    final db = ref.read(databaseProvider);
    if (kind == 'note') {
      final note = await showFreeTextDialog(context);
      if (note != null) await db.addPlanEntry(day: dayKey(day), slot: slot, note: note);
      return;
    }
    final picked = await showRecipePicker(context);
    final r = picked?.firstOrNull;
    if (r == null) return;
    final recipe = await db.getRecipe(r.id);
    await db.addPlanEntry(day: dayKey(day), slot: slot, recipeId: r.id, servings: recipe?.servings);
  }

  Future<void> _clearDay(BuildContext context, WidgetRef ref) async {
    final ok = await confirm(
      context,
      title: 'Clear ${weekdayNames[day.weekday - 1]}?',
      body: 'Every meal planned for ${dayLabel(day)} will be removed.',
      action: 'Clear day',
    );
    if (ok == true) await ref.read(databaseProvider).clearPlan(dayKey(day), dayKey(day));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      shape: isToday
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: scheme.primary, width: 2),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(text: weekdayNames[day.weekday - 1], style: theme.textTheme.titleMedium),
                        TextSpan(text: '  ${shortDate(day)}${isToday ? ' · Today' : ''}'),
                      ],
                    ),
                  ),
                ),
                if (entries.isNotEmpty)
                  PopupMenuButton<String>(
                    tooltip: 'Day options',
                    onSelected: (_) => _clearDay(context, ref),
                    itemBuilder: (_) => const [PopupMenuItem(value: 'clear', child: Text('Clear day'))],
                  )
                else
                  const SizedBox(height: 48),
              ],
            ),
            for (final slot in MealSlot.values)
              _SlotRow(
                slot: slot,
                entries: [
                  for (final e in entries)
                    if (e.slot == slot) e,
                ],
                onAdd: () => _add(context, ref, slot),
              ),
            _DayNutrition(entries: entries),
          ],
        ),
      ),
    );
  }
}

/// "≈ 1 850 kcal" for the day with the macro split; just the numbers, no targets.
class _DayNutrition extends ConsumerWidget {
  const _DayNutrition({required this.entries});
  final List<PlanEntry> entries;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = dayNutrition(entries, ref.watch(recipeEstimatesProvider));
    if (d.counted == 0) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '≈ ${formatKcal(d.total.kcal)} kcal'
            '${d.counted < d.recipes ? ' · ${d.counted} of ${d.recipes} meals with an estimate' : ''}',
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          MacroRow(macros: d.total, fibre: false),
        ],
      ),
    );
  }
}

class _SlotRow extends StatelessWidget {
  const _SlotRow({required this.slot, required this.entries, required this.onAdd});
  final MealSlot slot;
  final List<PlanEntry> entries;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 84,
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(slot.label, style: theme.textTheme.labelMedium),
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final e in entries) _EntryTile(entry: e),
              if (entries.isEmpty) const SizedBox(height: 40),
            ],
          ),
        ),
        IconButton(tooltip: 'Add to ${slot.label}', icon: const Icon(Icons.add, size: 20), onPressed: onAdd),
      ],
    );
  }
}

enum _EntryAction { servings, move, copy, remove }

class _EntryTile extends ConsumerWidget {
  const _EntryTile({required this.entry});
  final PlanEntry entry;

  Future<void> _actions(BuildContext context, WidgetRef ref) async {
    final action = await showModalBottomSheet<_EntryAction>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(entry.title, style: Theme.of(c).textTheme.titleMedium)),
            if (entry.isRecipe)
              ListTile(
                leading: const Icon(Icons.people_outline),
                title: const Text('Servings'),
                onTap: () => Navigator.pop(c, _EntryAction.servings),
              ),
            ListTile(
              leading: const Icon(Icons.drive_file_move_outline),
              title: const Text('Move to…'),
              onTap: () => Navigator.pop(c, _EntryAction.move),
            ),
            ListTile(
              leading: const Icon(Icons.copy_outlined),
              title: const Text('Copy to…'),
              onTap: () => Navigator.pop(c, _EntryAction.copy),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Remove'),
              onTap: () => Navigator.pop(c, _EntryAction.remove),
            ),
          ],
        ),
      ),
    );
    if (action == null || !context.mounted) return;
    final db = ref.read(databaseProvider);
    final day = parseDayKey(entry.day);
    switch (action) {
      case _EntryAction.servings:
        final v = await showServingsDialog(
          context,
          recipeServings: entry.recipeServings,
          initial: entry.servings ?? entry.recipeServings ?? 1,
        );
        if (v != null) await db.setPlanServings(entry.id, v);
      case _EntryAction.move || _EntryAction.copy:
        final move = action == _EntryAction.move;
        final t = await showPlanTargetDialog(
          context,
          title: move ? 'Move to' : 'Copy to',
          initialDay: day,
          initialSlot: entry.slot,
          confirm: move ? 'Move' : 'Copy',
        );
        if (t == null) return;
        move
            ? await db.movePlanEntry(entry.id, day: dayKey(t.day), slot: t.slot)
            : await db.copyPlanEntry(entry.id, day: dayKey(t.day), slot: t.slot);
      case _EntryAction.remove:
        await db.deletePlanEntry(entry.id);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final servings = entry.servings;
    final kcal = entryMacros(entry, ref.watch(recipeEstimatesProvider))?.kcal;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: entry.isRecipe ? () => context.push('/recipe/${entry.recipeId}') : () => _actions(context, ref),
      onLongPress: () => _actions(context, ref),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        child: Row(
          children: [
            Icon(
              entry.isRecipe ? Icons.restaurant_menu : Icons.notes,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                entry.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: entry.isRecipe ? null : const TextStyle(fontStyle: FontStyle.italic),
              ),
            ),
            if (entry.isRecipe && servings != null)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(servingsLabel(entry.recipeServings, servings), style: theme.textTheme.labelSmall),
              ),
            if (kcal != null)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text('≈ ${formatKcal(kcal)} kcal', style: theme.textTheme.labelSmall),
              ),
          ],
        ),
      ),
    );
  }
}
