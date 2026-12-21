import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../askbro/ask_query.dart';
import '../discover/discover_providers.dart';
import '../discover/taste_profile.dart';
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
  late Set<String> _languages = ref.read(discoverSettingsProvider).languages;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final prefs = ref.read(askBroPrefsProvider);
    final showDiscover = ref.watch(showDiscoverProvider);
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
          const Divider(height: 40),
          SwitchListTile(
            key: const Key('pref-discover'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Show Discover'),
            subtitle: const Text(
              'Recipe videos picked from what you save, in Ask Bro. Searches YouTube with a few short terms, '
              'only when you open it. Turning it off deletes its results.',
            ),
            value: showDiscover,
            onChanged: (on) => ref.read(showDiscoverProvider.notifier).set(on),
          ),
          if (showDiscover) ...[
            const SizedBox(height: 8),
            Text('Discover languages', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Hindi and Marathi videos are searched when you save recipes in that language.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final MapEntry(key: code, value: name) in discoverLanguages.entries)
                  FilterChip(
                    key: ValueKey('pref-discover-lang-$code'),
                    label: Text(name),
                    selected: _languages.contains(code),
                    onSelected: (on) {
                      final next = {..._languages};
                      on ? next.add(code) : next.remove(code);
                      if (next.isEmpty) return; // at least one
                      setState(() => _languages = next);
                      ref.read(discoverSettingsProvider).setLanguages(next);
                    },
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
