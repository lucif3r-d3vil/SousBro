import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../cook/cook_view.dart';
import '../../cook/scale.dart';
import '../../cook/units.dart';
import '../../data/recipe.dart';
import '../format.dart';

/// Servings stepper (or a multiplier, for recipes without servings) and the Metric / US
/// toggle. Shared by the recipe page and cook mode; display-only.
class ScaleControls extends ConsumerWidget {
  const ScaleControls({super.key, required this.recipe});
  final Recipe recipe;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final factor = ref.watch(recipeScaleProvider(recipe.id));
    final scale = ref.read(recipeScaleProvider(recipe.id).notifier);
    final units = ref.watch(unitSystemProvider);
    final base = recipe.servings;
    final steps = base == null || base <= 0 ? multiplierSteps : servingSteps(base);
    final current = base == null || base <= 0 ? factor : base * factor;
    void move(int dir) {
      final next = stepFrom(steps, current, dir);
      scale.set(base == null || base <= 0 ? next : next / base);
    }

    final label = base == null || base <= 0 ? '${formatQuantity(factor)}×' : 'Serves ${formatQuantity(current)}';
    return Wrap(
      spacing: 12,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton.outlined(
              icon: const Icon(Icons.remove),
              tooltip: base == null ? 'Smaller' : 'Fewer servings',
              onPressed: current > steps.first + 1e-9 ? () => move(-1) : null,
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 88),
              child: Text(
                label,
                key: const Key('scale-label'),
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
            ),
            IconButton.outlined(
              icon: const Icon(Icons.add),
              tooltip: base == null ? 'Bigger' : 'More servings',
              onPressed: current < steps.last - 1e-9 ? () => move(1) : null,
            ),
            if (factor != 1) TextButton(onPressed: () => scale.set(1), child: const Text('Reset')),
          ],
        ),
        SegmentedButton<UnitSystem>(
          showSelectedIcon: false,
          emptySelectionAllowed: true,
          segments: const [
            ButtonSegment(value: UnitSystem.metric, label: Text('Metric')),
            ButtonSegment(value: UnitSystem.us, label: Text('US')),
          ],
          selected: {if (units != UnitSystem.original) units},
          onSelectionChanged: (v) => ref.read(unitSystemProvider.notifier).set(v.firstOrNull ?? UnitSystem.original),
        ),
      ],
    );
  }
}
