import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../askbro/ask_prefs.dart';
import '../../askbro/ask_query.dart';
import '../../askbro/scorer.dart';
import '../../data/db/plan_queries.dart';
import '../../data/recipe.dart';
import '../../grocery/grocery_names.dart';
import '../../plan/plan_providers.dart';
import '../../providers.dart';
import 'bro_results.dart';
import 'bro_widgets.dart';

/// "What can I cook?": ingredients as chips, saved recipes ranked by coverage, then AI ideas
/// built mainly from them. Uses the diet and avoid list from Settings > Preferences.
class WhatCanICookScreen extends ConsumerStatefulWidget {
  const WhatCanICookScreen({super.key});

  @override
  ConsumerState<WhatCanICookScreen> createState() => _WhatCanICookScreenState();
}

class _WhatCanICookScreenState extends ConsumerState<WhatCanICookScreen> {
  List<String> _haves = const [];
  int _run = 0;
  AskQuery? _query;

  void _add(Iterable<String> names) {
    final seen = {for (final h in _haves) normalizeName(h)};
    setState(
      () =>
          _haves = [..._haves, ...names.map((n) => n.trim()).where((n) => n.isNotEmpty && seen.add(normalizeName(n)))],
    );
  }

  Future<void> _addTicked() async {
    final items = await ref.read(databaseProvider).watchGrocery().first;
    final ticked = [
      for (final i in items)
        if (i.checked) i.name,
    ];
    if (!mounted) return;
    if (ticked.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Nothing ticked on your grocery list yet.')));
      return;
    }
    _add(ticked);
  }

  void _find() {
    final prefs = ref.read(askBroPrefsProvider);
    setState(() {
      _run++;
      _query = AskQuery(
        diet: prefs.diet,
        avoid: prefs.avoid,
        onHand: AskBroPrefs.cleanList(_haves),
        mainlyOnHand: true,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final staples = ref.read(pantryStoreProvider).staples;
    final prefs = ref.read(askBroPrefsProvider);
    final rules = [?prefs.diet?.label, if (prefs.avoid.isNotEmpty) 'no ${prefs.avoid.join(', ')}'];
    final q = _query;
    return Scaffold(
      appBar: AppBar(title: const Text('What can I cook?')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const BroBubble("Tell me what you've got and I'll find what you can cook 🍳"),
          const SizedBox(height: 8),
          ChipListInput(
            fieldKey: const Key('have-field'),
            items: _haves,
            hint: 'e.g. paneer, palak, tomato',
            onChanged: (v) => setState(() => _haves = v),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              ActionChip(
                key: const Key('use-pantry'),
                avatar: const Icon(Icons.kitchen_outlined, size: 18),
                label: const Text('Use my pantry'),
                onPressed: () => _add(staples),
              ),
              ActionChip(
                key: const Key('use-ticked'),
                avatar: const Icon(Icons.check_box_outlined, size: 18),
                label: const Text('Ticked groceries'),
                onPressed: _addTicked,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Pantry staples (${staples.join(', ')}) always count as available.'
            '${rules.isEmpty ? '' : ' Your preferences: ${rules.join(' · ')}.'}',
            style: theme.textTheme.bodySmall,
          ),
          if (rules.isEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => context.push('/settings/preferences'),
                child: const Text('Set your diet and allergies'),
              ),
            ),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const Key('find'),
            onPressed: _haves.isEmpty ? null : _find,
            icon: const Icon(Icons.search),
            label: const Text('Find recipes'),
          ),
          if (q != null) ...[
            const SizedBox(height: 16),
            FutureBuilder<List<Recipe>>(
              key: ValueKey('coverage-run-$_run'),
              future: ref.read(databaseProvider).activeRecipes(),
              builder: (context, snap) {
                if (!snap.hasData) return const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator());
                return CoverageList(
                  matches: rankByCoverage(snap.data!, q.onHand, staples: staples, diet: q.diet, avoid: q.avoid),
                );
              },
            ),
            const SizedBox(height: 8),
            BroIdeas(key: ValueKey('cook-ideas-$_run'), query: q, staples: staples),
          ],
        ],
      ),
    );
  }
}
