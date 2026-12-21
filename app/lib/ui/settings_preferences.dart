import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../askbro/ask_query.dart';
import '../providers.dart';
import 'askbro/bro_widgets.dart';

/// Settings > Preferences: the diet and avoid list Ask Bro and "What can I cook?" start with.
class PreferencesScreen extends ConsumerStatefulWidget {
  const PreferencesScreen({super.key});

  @override
  ConsumerState<PreferencesScreen> createState() => _PreferencesScreenState();
}

class _PreferencesScreenState extends ConsumerState<PreferencesScreen> {
  late AskDiet? _diet = ref.read(askBroPrefsProvider).diet;
  late List<String> _avoid = ref.read(askBroPrefsProvider).avoid;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final prefs = ref.read(askBroPrefsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Preferences')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Text('Diet', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text('Ask Bro sticks to this unless you pick another one.', style: theme.textTheme.bodySmall),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: const Text('No preference'),
                selected: _diet == null,
                onSelected: (_) {
                  setState(() => _diet = null);
                  prefs.setDiet(null);
                },
              ),
              for (final d in AskDiet.values)
                ChoiceChip(
                  key: ValueKey('pref-diet-${d.key}'),
                  label: Text(d.label),
                  selected: _diet == d,
                  onSelected: (_) {
                    setState(() => _diet = d);
                    prefs.setDiet(d);
                  },
                ),
            ],
          ),
          if (_diet == AskDiet.jain) ...[
            const SizedBox(height: 4),
            Text('Jain: no onion, garlic, ginger or other root vegetables.', style: theme.textTheme.bodySmall),
          ],
          const Divider(height: 40),
          Text('Anything to avoid?', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Allergies and dislikes. Recipes with these are never suggested, and Bro never cooks with them. '
            'Hindi and Marathi names count too (peanuts also catches shengdana and moongphali).',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          ChipListInput(
            fieldKey: const Key('pref-avoid-field'),
            items: _avoid,
            hint: 'e.g. peanuts, mushrooms',
            onChanged: (v) {
              setState(() => _avoid = v);
              prefs.setAvoid(v);
            },
          ),
        ],
      ),
    );
  }
}
