import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../cook/scale.dart';
import '../../data/recipe.dart';
import '../../plan/meal_plan.dart';
import '../../plan/plan_dates.dart';
import '../../providers.dart';
import '../format.dart';

/// Where (and for how many) to plan a meal.
class PlanTarget {
  const PlanTarget(this.day, this.slot, this.servings);
  final DateTime day;
  final MealSlot slot;

  /// Servings, or a multiplier for a recipe without servings. Null when not asked.
  final double? servings;
}

String dayLabel(DateTime d) => '${weekdayNames[d.weekday - 1].substring(0, 3)} ${shortDate(d)}';

String servingsLabel(double? recipeServings, double value) =>
    recipeServings == null || recipeServings <= 0 ? '${formatQuantity(value)}×' : 'Serves ${formatQuantity(value)}';

/// Day + slot (+ servings when [askServings]) for "Add to plan", "Move to" and "Copy to".
Future<PlanTarget?> showPlanTargetDialog(
  BuildContext context, {
  required String title,
  required DateTime initialDay,
  MealSlot initialSlot = MealSlot.dinner,
  bool askServings = false,
  double? recipeServings,
  double? initialServings,
  String confirm = 'Add',
}) => showDialog<PlanTarget>(
  context: context,
  builder: (_) => _PlanTargetDialog(
    title: title,
    initialDay: dateOnly(initialDay),
    initialSlot: initialSlot,
    askServings: askServings,
    recipeServings: recipeServings,
    initialServings: initialServings,
    confirm: confirm,
  ),
);

class _PlanTargetDialog extends StatefulWidget {
  const _PlanTargetDialog({
    required this.title,
    required this.initialDay,
    required this.initialSlot,
    required this.askServings,
    required this.recipeServings,
    required this.initialServings,
    required this.confirm,
  });

  final String title;
  final DateTime initialDay;
  final MealSlot initialSlot;
  final bool askServings;
  final double? recipeServings;
  final double? initialServings;
  final String confirm;

  @override
  State<_PlanTargetDialog> createState() => _PlanTargetDialogState();
}

class _PlanTargetDialogState extends State<_PlanTargetDialog> {
  late DateTime _day = widget.initialDay;
  late MealSlot _slot = widget.initialSlot;
  late double _servings = widget.initialServings ?? (widget.recipeServings ?? 1);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          OutlinedButton.icon(
            key: const Key('plan-day'),
            icon: const Icon(Icons.calendar_today_outlined),
            label: Text(dayLabel(_day)),
            onPressed: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: _day,
                firstDate: _day.subtract(const Duration(days: 365)),
                lastDate: _day.add(const Duration(days: 365)),
              );
              if (picked != null) setState(() => _day = dateOnly(picked));
            },
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final s in MealSlot.values)
                ChoiceChip(label: Text(s.label), selected: s == _slot, onSelected: (_) => setState(() => _slot = s)),
            ],
          ),
          if (widget.askServings) ...[
            const SizedBox(height: 12),
            ServingsStepper(
              recipeServings: widget.recipeServings,
              value: _servings,
              onChanged: (v) => setState(() => _servings = v),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.pop(context, PlanTarget(_day, _slot, widget.askServings ? _servings : null)),
          child: Text(widget.confirm),
        ),
      ],
    );
  }
}

/// − Serves 4 + (or 1× for a recipe without servings), using the recipe page's steps.
class ServingsStepper extends StatelessWidget {
  const ServingsStepper({super.key, required this.recipeServings, required this.value, required this.onChanged});
  final double? recipeServings;
  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final base = recipeServings;
    final steps = base == null || base <= 0 ? multiplierSteps : servingSteps(base);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton.outlined(
          icon: const Icon(Icons.remove),
          tooltip: 'Fewer',
          onPressed: value > steps.first + 1e-9 ? () => onChanged(stepFrom(steps, value, -1)) : null,
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 96),
          child: Text(
            servingsLabel(base, value),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        IconButton.outlined(
          icon: const Icon(Icons.add),
          tooltip: 'More',
          onPressed: value < steps.last - 1e-9 ? () => onChanged(stepFrom(steps, value, 1)) : null,
        ),
      ],
    );
  }
}

Future<double?> showServingsDialog(BuildContext context, {double? recipeServings, required double initial}) =>
    showDialog<double>(
      context: context,
      builder: (context) {
        var value = initial;
        return StatefulBuilder(
          builder: (context, setState) => AlertDialog(
            title: const Text('Servings'),
            content: ServingsStepper(
              recipeServings: recipeServings,
              value: value,
              onChanged: (v) => setState(() => value = v),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(context, value), child: const Text('Save')),
            ],
          ),
        );
      },
    );

/// "Leftovers", "Eat out" or anything else.
Future<String?> showFreeTextDialog(BuildContext context) => showDialog<String>(
  context: context,
  builder: (context) {
    final controller = TextEditingController();
    void submit() {
      final text = controller.text.trim();
      if (text.isNotEmpty) Navigator.pop(context, text);
    }

    return AlertDialog(
      title: const Text('Add a note'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: controller,
            autofocus: true,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(hintText: 'Leftovers, eat out…'),
            onSubmitted: (_) => submit(),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final s in ['Leftovers', 'Eat out', 'Order in'])
                ActionChip(label: Text(s), onPressed: () => Navigator.pop(context, s)),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: submit, child: const Text('Add')),
      ],
    );
  },
);

/// Search and pick recipes: one (tap) or several ([multi], with Done).
Future<List<RecipeSummary>?> showRecipePicker(BuildContext context, {bool multi = false}) => Navigator.of(context)
    .push<List<RecipeSummary>>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => _RecipePicker(multi: multi)));

class _RecipePicker extends ConsumerStatefulWidget {
  const _RecipePicker({required this.multi});
  final bool multi;

  @override
  ConsumerState<_RecipePicker> createState() => _RecipePickerState();
}

class _RecipePickerState extends ConsumerState<_RecipePicker> {
  String _query = '';
  final _picked = <String, RecipeSummary>{};

  @override
  Widget build(BuildContext context) {
    final recipes = ref.watch(recipesProvider(_query));
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.multi ? 'Choose recipes' : 'Choose a recipe'),
        actions: [
          if (widget.multi)
            TextButton(
              onPressed: _picked.isEmpty ? null : () => Navigator.pop(context, _picked.values.toList()),
              child: Text(_picked.isEmpty ? 'Done' : 'Done (${_picked.length})'),
            ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(64),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: SearchBar(
              autoFocus: !widget.multi,
              hintText: 'Search recipes or ingredients',
              leading: const Icon(Icons.search),
              elevation: const WidgetStatePropertyAll(0),
              onChanged: (q) => setState(() => _query = q.trim()),
            ),
          ),
        ),
      ),
      body: recipes.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text("Couldn't load recipes: $e")),
        data: (list) => list.isEmpty
            ? Center(child: Text(_query.isEmpty ? 'No recipes yet.' : 'No recipes match "$_query".'))
            : ListView.builder(
                itemCount: list.length,
                itemBuilder: (context, i) {
                  final r = list[i];
                  if (!widget.multi) {
                    return ListTile(title: Text(r.title), onTap: () => Navigator.pop(context, [r]));
                  }
                  return CheckboxListTile(
                    title: Text(r.title),
                    value: _picked.containsKey(r.id),
                    onChanged: (on) => setState(() => on == true ? _picked[r.id] = r : _picked.remove(r.id)),
                  );
                },
              ),
      ),
    );
  }
}
