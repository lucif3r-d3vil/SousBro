import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../nutrition/nutrition_providers.dart';

/// Settings > Nutrition: the estimate switches.
class NutritionSettings extends ConsumerWidget {
  const NutritionSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(showNutritionProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Nutrition', style: Theme.of(context).textTheme.titleMedium),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Show nutrition estimates'),
          subtitle: const Text(
            'Calories and macros worked out on your phone from USDA data. Always an estimate, '
            'shown only when most ingredients are matched.',
          ),
          value: on,
          onChanged: (v) => ref.read(showNutritionProvider.notifier).set(v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('kcal on recipe cards'),
          value: on && ref.watch(showKcalOnCardsProvider),
          onChanged: on ? (v) => ref.read(showKcalOnCardsProvider.notifier).set(v) : null,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Match unknown ingredients with AI'),
          subtitle: const Text(
            'One request per recipe, when you first open its nutrition. The AI only picks a food '
            'from a short list in the app; the numbers never come from the AI. Free models only, '
            'like imports.',
          ),
          value: on && ref.watch(nutritionAiMatchProvider),
          onChanged: on ? (v) => ref.read(nutritionAiMatchProvider.notifier).set(v) : null,
        ),
      ],
    );
  }
}
