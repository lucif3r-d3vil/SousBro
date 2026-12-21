import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../askbro/ask_query.dart';
import '../../askbro/bro_ai.dart';
import '../../askbro/scorer.dart';
import '../../data/recipe.dart';
import '../../providers.dart';
import 'bro_actions.dart';

/// Card actions, one compact row.
class _Actions extends StatelessWidget {
  const _Actions(this.children);
  final List<Widget> children;

  @override
  Widget build(BuildContext context) =>
      Wrap(spacing: 4, runSpacing: 0, crossAxisAlignment: WrapCrossAlignment.center, children: children);
}

Widget _sectionTitle(BuildContext context, String text) => Padding(
  padding: const EdgeInsets.only(top: 8, bottom: 8),
  child: Text(text, style: Theme.of(context).textTheme.titleLarge),
);

/// "From your recipes": the top 3, each with a why. Shuffle swaps a card for the next best.
class SavedSuggestions extends ConsumerStatefulWidget {
  const SavedSuggestions({super.key, required this.ranked, required this.query});
  final List<Suggestion> ranked;
  final AskQuery query;

  @override
  ConsumerState<SavedSuggestions> createState() => _SavedSuggestionsState();
}

class _SavedSuggestionsState extends ConsumerState<SavedSuggestions> {
  late final List<int> _shown = [for (var i = 0; i < widget.ranked.length && i < 3; i++) i];
  late int _next = _shown.length;

  void _shuffle(int slot) => setState(() {
    if (widget.ranked.length <= _shown.length) return;
    // Next unseen; after the end, start again from the top (skipping what's on screen).
    for (var tries = 0; tries < widget.ranked.length; tries++) {
      if (_next >= widget.ranked.length) _next = 0;
      final candidate = _next++;
      if (!_shown.contains(candidate)) {
        _shown[slot] = candidate;
        return;
      }
    }
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle(context, 'From your recipes'),
        if (_shown.isEmpty)
          Text(
            "Nothing saved fits this one. No stress, Bro's got ideas below 👇",
            key: const Key('saved-none'),
            style: theme.textTheme.bodyMedium,
          ),
        for (final (slot, i) in _shown.indexed)
          Card(
            key: ValueKey('saved-${widget.ranked[i].recipe.id}'),
            margin: const EdgeInsets.only(bottom: 12),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    onTap: () => context.push('/recipe/${widget.ranked[i].recipe.id}'),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(widget.ranked[i].recipe.title, style: theme.textTheme.titleMedium),
                        const SizedBox(height: 2),
                        Text(widget.ranked[i].why, style: theme.textTheme.bodyMedium),
                      ],
                    ),
                  ),
                  _Actions([
                    TextButton.icon(
                      onPressed: () => cookNow(context, widget.ranked[i].recipe.id),
                      icon: const Icon(Icons.soup_kitchen_outlined, size: 18),
                      label: const Text('Cook now'),
                    ),
                    TextButton.icon(
                      onPressed: () => addToPlan(
                        context,
                        ref,
                        widget.ranked[i].recipe,
                        meal: widget.query.meal,
                        people: widget.query.people,
                      ),
                      icon: const Icon(Icons.calendar_month_outlined, size: 18),
                      label: const Text('Add to plan'),
                    ),
                    IconButton(
                      tooltip: 'Shuffle again',
                      onPressed: widget.ranked.length > _shown.length ? () => _shuffle(slot) : null,
                      icon: const Icon(Icons.shuffle),
                    ),
                  ]),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// "What can I cook?": saved recipes by coverage, with what's missing.
class CoverageList extends ConsumerWidget {
  const CoverageList({super.key, required this.matches, this.meal});
  final List<CoverageMatch> matches;
  final Meal? meal;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle(context, 'From your recipes'),
        if (matches.isEmpty)
          Text(
            "None of your saved recipes use these yet. Bro's got ideas below 👇",
            key: const Key('coverage-none'),
            style: theme.textTheme.bodyMedium,
          ),
        for (final m in matches.take(10))
          Card(
            key: ValueKey('coverage-${m.recipe.id}'),
            margin: const EdgeInsets.only(bottom: 12),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    onTap: () => context.push('/recipe/${m.recipe.id}'),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(m.recipe.title, style: theme.textTheme.titleMedium),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Expanded(
                              child: LinearProgressIndicator(
                                value: m.coverage,
                                minHeight: 6,
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Text(m.label, style: theme.textTheme.labelLarge),
                          ],
                        ),
                        if (m.missing.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text('Missing: ${m.missing.join(', ')}', style: theme.textTheme.bodyMedium),
                        ],
                      ],
                    ),
                  ),
                  _Actions([
                    TextButton.icon(
                      onPressed: () => cookNow(context, m.recipe.id),
                      icon: const Icon(Icons.soup_kitchen_outlined, size: 18),
                      label: const Text('Cook now'),
                    ),
                    TextButton.icon(
                      onPressed: () => addToPlan(context, ref, m.recipe, meal: meal),
                      icon: const Icon(Icons.calendar_month_outlined, size: 18),
                      label: const Text('Add to plan'),
                    ),
                    if (m.missing.isNotEmpty)
                      TextButton.icon(
                        key: ValueKey('add-missing-${m.recipe.id}'),
                        onPressed: () async {
                          final n = await addMissingToGroceries(ref, m.missing);
                          if (!context.mounted) return;
                          final router = GoRouter.maybeOf(context);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                n == 0
                                    ? 'Already on your grocery list'
                                    : 'Added $n item${n == 1 ? '' : 's'} to your grocery list',
                              ),
                              action: router == null
                                  ? null
                                  : SnackBarAction(label: 'List', onPressed: () => router.go('/groceries')),
                            ),
                          );
                        },
                        icon: const Icon(Icons.add_shopping_cart, size: 18),
                        label: const Text('Add missing to grocery list'),
                      ),
                  ]),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// "New ideas from Bro": up to 3 AI ideas, loaded once. The full recipe is written only when
/// the user taps one (Cook now, Add to plan, Save or the card itself).
class BroIdeas extends ConsumerStatefulWidget {
  const BroIdeas({super.key, required this.query, this.staples = const []});
  final AskQuery query;
  final List<String> staples;

  @override
  ConsumerState<BroIdeas> createState() => _BroIdeasState();
}

class _BroIdeasState extends ConsumerState<BroIdeas> {
  bool _loading = true;
  bool _needsKey = false;
  ({String message, String detail})? _failed;
  List<BroIdea> _ideas = [];
  final _pool = <BroIdea>[];
  final _seen = <String>{};
  final _saved = <String, Recipe>{}; // by idea title
  int? _busySlot;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<List<BroIdea>?> _fetch() async {
    final out = await ref.read(broAiProvider).ideas(widget.query, staples: widget.staples, exclude: _seen);
    if (!mounted) return null;
    switch (out) {
      case BroOk(:final value):
        _seen.addAll(value.map((i) => i.title));
        return value;
      case BroNeedsKey():
        setState(() => _needsKey = true);
      case BroFailed(:final message, :final detail):
        setState(() => _failed = (message: message, detail: detail));
    }
    return null;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = null;
      _needsKey = false;
    });
    final ideas = await _fetch();
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (ideas != null) _ideas = ideas;
    });
  }

  Future<void> _shuffle(int slot) async {
    if (_pool.isEmpty) {
      setState(() => _busySlot = slot);
      final more = await _fetch();
      if (!mounted) return;
      setState(() => _busySlot = null);
      if (more == null || more.isEmpty) return;
      _pool.addAll(more);
    }
    setState(() => _ideas[slot] = _pool.removeAt(0));
  }

  /// The saved recipe for [idea], writing and reviewing it first if needed.
  Future<Recipe?> _ensure(BroIdea idea) async {
    if (_saved[idea.title] case final r?) return r;
    final r = await generateAndReview(context, ref, widget.query, idea, staples: widget.staples);
    if (r != null && mounted) setState(() => _saved[idea.title] = r);
    return r;
  }

  Future<void> _cook(BroIdea idea) async {
    final r = await _ensure(idea);
    if (r != null && mounted) cookNow(context, r.id);
  }

  Future<void> _plan(BroIdea idea) async {
    final r = await _ensure(idea);
    if (r != null && mounted) await addToPlan(context, ref, r, meal: widget.query.meal, people: widget.query.people);
  }

  Future<void> _save(BroIdea idea) async {
    final r = await _ensure(idea);
    if (r == null || !mounted) return;
    final router = GoRouter.maybeOf(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Saved "${r.title}" to your recipes'),
        action: router == null ? null : SnackBarAction(label: 'View', onPressed: () => router.push('/recipe/${r.id}')),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle(context, 'New ideas from Bro'),
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Row(
              children: [
                SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                SizedBox(width: 12),
                Text('Bro is thinking…'),
              ],
            ),
          )
        else if (_needsKey)
          Card(
            key: const Key('ideas-need-key'),
            child: ListTile(
              leading: const Icon(Icons.key_outlined),
              title: const Text('Want fresh ideas? Add a free API key'),
              subtitle: const Text('A free Gemini key from aistudio.google.com is enough.'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push('/settings'),
            ),
          )
        else if (_failed case final f?)
          Card(
            child: ListTile(
              leading: const Icon(Icons.error_outline),
              title: Text(f.message),
              subtitle: const Text('Tap for details'),
              trailing: TextButton(onPressed: _load, child: const Text('Retry')),
              onTap: () => showBroFailure(context, "Bro's stumped", f.message, f.detail),
            ),
          ),
        for (final (slot, idea) in _ideas.indexed)
          Card(
            key: ValueKey('idea-${idea.title}'),
            margin: const EdgeInsets.only(bottom: 12),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    onTap: () async {
                      final r = await _ensure(idea);
                      if (r != null && context.mounted) context.push('/recipe/${r.id}');
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(child: Text(idea.title, style: theme.textTheme.titleMedium)),
                            Icon(Icons.auto_awesome, size: 18, color: theme.colorScheme.primary),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(idea.line, style: theme.textTheme.bodyMedium),
                        const SizedBox(height: 2),
                        Text(idea.why, style: theme.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic)),
                      ],
                    ),
                  ),
                  if (_busySlot == slot)
                    const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: LinearProgressIndicator())
                  else
                    _Actions([
                      TextButton.icon(
                        onPressed: () => _cook(idea),
                        icon: const Icon(Icons.soup_kitchen_outlined, size: 18),
                        label: const Text('Cook now'),
                      ),
                      TextButton.icon(
                        onPressed: () => _plan(idea),
                        icon: const Icon(Icons.calendar_month_outlined, size: 18),
                        label: const Text('Add to plan'),
                      ),
                      TextButton.icon(
                        key: ValueKey('save-${idea.title}'),
                        onPressed: _saved.containsKey(idea.title) ? null : () => _save(idea),
                        icon: Icon(
                          _saved.containsKey(idea.title) ? Icons.check : Icons.bookmark_add_outlined,
                          size: 18,
                        ),
                        label: Text(_saved.containsKey(idea.title) ? 'Saved' : 'Save'),
                      ),
                      IconButton(
                        tooltip: 'Shuffle again',
                        onPressed: _busySlot == null ? () => _shuffle(slot) : null,
                        icon: const Icon(Icons.shuffle),
                      ),
                    ]),
                ],
              ),
            ),
          ),
        if (!_loading && !_needsKey && _ideas.isNotEmpty)
          Text(
            'Ideas are AI-written. The full recipe is written when you tap one, and you review it before it saves.',
            style: theme.textTheme.bodySmall,
          ),
      ],
    );
  }
}
