import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../askbro/ask_prefs.dart';
import '../../askbro/ask_query.dart';
import '../../askbro/scorer.dart';
import '../../data/recipe.dart';
import '../../discover/discover_providers.dart';
import '../../plan/plan_providers.dart';
import '../../providers.dart';
import 'bro_results.dart';
import 'bro_widgets.dart';

enum _Step { mood, diet, taste, time, meal, people, cuisine, avoid, fridge, done }

const _questions = {
  _Step.mood: "What's the mood today?",
  _Step.diet: 'Any diet I should stick to?',
  _Step.taste: 'Craving a flavour?',
  _Step.time: 'How much time have we got?',
  _Step.meal: 'Which meal is this for?',
  _Step.people: 'Cooking for how many?',
  _Step.cuisine: 'Any cuisine in mind? Totally optional.',
  _Step.avoid: 'Anything to avoid? Allergies, dislikes, that one vegetable…',
  _Step.fridge: "What's in your fridge? Add a few things and I'll work them in.",
};

const _cuisines = ['Indian', 'Maharashtrian', 'South Indian', 'Punjabi', 'Chinese', 'Italian', 'Thai', 'Mexican'];

/// The Ask Bro tab: a short chat (every question skippable), then suggestions from saved
/// recipes and new AI ideas. "What can I cook?" lives here too.
class AskBroScreen extends ConsumerStatefulWidget {
  const AskBroScreen({super.key});

  @override
  ConsumerState<AskBroScreen> createState() => _AskBroScreenState();
}

class _AskBroScreenState extends ConsumerState<AskBroScreen> {
  _Step? _step; // null: the start card
  final _history = <(String question, String answer, bool skipped)>[];
  late AskQuery _q;
  int _people = 2;
  final _cuisine = TextEditingController();
  final _typed = TextEditingController();
  List<String> _avoid = const [];
  List<String> _fridge = const [];
  bool _remember = false;
  int _run = 0; // a new key per finished chat, so results reload
  final _scroll = ScrollController();

  AskBroPrefs get _prefs => ref.read(askBroPrefsProvider);

  @override
  void initState() {
    super.initState();
    _reset();
  }

  @override
  void dispose() {
    _cuisine.dispose();
    _typed.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _reset() {
    _q = AskQuery(diet: _prefs.diet, avoid: _prefs.avoid);
    _avoid = _prefs.avoid;
    _fridge = const [];
    _people = 2;
    _remember = false;
    _cuisine.clear();
    _typed.clear();
    _history.clear();
    _step = null;
  }

  void _scrollDown() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_scroll.hasClients) {
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  });

  /// Records [answer] for the current step and moves on.
  void _answer(String answer, AskQuery Function(AskQuery q) apply, {bool skipped = false}) {
    final step = _step!;
    setState(() {
      _history.add((_questions[step]!, answer, skipped));
      _q = apply(_q);
      _typed.clear();
      _step = _Step.values[step.index + 1];
      if (_step == _Step.done) _finish();
    });
    _scrollDown();
  }

  /// Skip. Diet and avoid keep the saved defaults (Settings > Preferences): skipping must never
  /// drop an allergy.
  void _skip() {
    final step = _step!;
    final usual = switch (step) {
      _Step.diet => _prefs.diet?.label,
      _Step.avoid => _prefs.avoid.isEmpty ? null : _prefs.avoid.join(', '),
      _ => null,
    };
    _answer(
      usual == null ? 'Skip' : 'Skip · using your usual: $usual',
      (q) => step == _Step.people ? q.copyWith(people: null) : q,
      skipped: true,
    );
  }

  /// Typed instead of tapping: kept as a wish for Bro.
  void _typedAnswer() {
    final t = _typed.text.trim();
    if (t.isEmpty) return;
    _answer(t, (q) => q.copyWith(note: [?q.note, t].join('; ')));
  }

  void _finish() {
    _run++;
    if (_remember) {
      _prefs.setDiet(_q.diet);
      _prefs.setAvoid(_q.avoid);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Ask Bro'),
        actions: [
          if (_step != null)
            IconButton(tooltip: 'Start over', icon: const Icon(Icons.refresh), onPressed: () => setState(_reset)),
        ],
      ),
      body: ListView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const BroBubble("Hey! Bro's got you 👨‍🍳"),
          if (_step == null) ...[
            const BroBubble("Want me to pick something, or shall we see what you can cook with what's in the kitchen?"),
            const SizedBox(height: 8),
            FilledButton.icon(
              key: const Key('ask-start'),
              onPressed: () => setState(() => _step = _Step.mood),
              icon: const Icon(Icons.chat_bubble_outline),
              label: const Text('Help me pick a dish'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('ask-cook'),
              onPressed: () => context.push('/ask/cook'),
              icon: const Icon(Icons.kitchen_outlined),
              label: const Text('What can I cook?'),
            ),
            if (ref.watch(showDiscoverProvider)) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const Key('ask-discover'),
                onPressed: () => context.push('/discover'),
                icon: const Icon(Icons.explore_outlined),
                label: const Text('Discover recipe videos'),
              ),
            ],
          ] else ...[
            for (final (question, answer, skipped) in _history) ...[
              BroBubble(question),
              UserBubble(answer, skipped: skipped),
            ],
            if (_step == _Step.done)
              ..._results(theme)
            else ...[
              BroBubble(_questions[_step]!),
              const SizedBox(height: 4),
              _answers(theme),
            ],
          ],
        ],
      ),
    );
  }

  Widget _choices<T>(List<T> values, String Function(T) label, T? selected, AskQuery Function(AskQuery, T) apply) =>
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final v in values)
            ChoiceChip(
              label: Text(label(v)),
              selected: v == selected,
              onSelected: (_) => _answer(label(v), (q) => apply(q, v)),
            ),
        ],
      );

  Widget _skipRow({VoidCallback? onNext, String nextLabel = 'Next', bool typed = true}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (typed)
        TextField(
          controller: _typed,
          decoration: InputDecoration(
            hintText: 'Or type it…',
            suffixIcon: IconButton(icon: const Icon(Icons.send), tooltip: 'Send', onPressed: _typedAnswer),
          ),
          onSubmitted: (_) => _typedAnswer(),
        ),
      const SizedBox(height: 8),
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(key: const Key('skip'), onPressed: _skip, child: const Text('Skip')),
          if (onNext != null) ...[
            const SizedBox(width: 8),
            FilledButton(key: const Key('next'), onPressed: onNext, child: Text(nextLabel)),
          ],
        ],
      ),
    ],
  );

  Widget _answers(ThemeData theme) {
    final step = _step!;
    final body = switch (step) {
      _Step.mood => _choices(Mood.values, (m) => '${m.emoji} ${m.label}', _q.mood, (q, m) => q.copyWith(mood: m)),
      _Step.diet => _choices(AskDiet.values, (d) => d.label, _q.diet, (q, d) => q.copyWith(diet: d)),
      _Step.taste => _choices(Taste.values, (t) => '${t.emoji} ${t.label}', _q.taste, (q, t) => q.copyWith(taste: t)),
      _Step.time => _choices(TimeLimit.values, (t) => t.label, _q.time, (q, t) => q.copyWith(time: t)),
      _Step.meal => _choices(Meal.values, (m) => m.label, _q.meal, (q, m) => q.copyWith(meal: m)),
      _Step.people => Row(
        children: [
          IconButton.outlined(
            icon: const Icon(Icons.remove),
            tooltip: 'Fewer',
            onPressed: _people > 1 ? () => setState(() => _people--) : null,
          ),
          SizedBox(
            width: 96,
            child: Text(
              '$_people ${_people == 1 ? 'person' : 'people'}',
              key: const Key('people-count'),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
          ),
          IconButton.outlined(
            icon: const Icon(Icons.add),
            tooltip: 'More',
            onPressed: _people < 20 ? () => setState(() => _people++) : null,
          ),
        ],
      ),
      _Step.cuisine => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final c in _cuisines)
                ActionChip(
                  label: Text(c),
                  onPressed: () => _answer(c, (q) => q.copyWith(cuisine: c)),
                ),
            ],
          ),
          TextField(
            controller: _cuisine,
            decoration: const InputDecoration(hintText: 'Or type one (e.g. Goan)'),
            onSubmitted: (_) => _nextCuisine(),
          ),
        ],
      ),
      _Step.avoid => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ChipListInput(
            fieldKey: const Key('avoid-field'),
            items: _avoid,
            hint: 'e.g. peanuts, mushrooms',
            onChanged: (v) => setState(() => _avoid = v),
          ),
          CheckboxListTile(
            key: const Key('remember'),
            contentPadding: EdgeInsets.zero,
            value: _remember,
            onChanged: (v) => setState(() => _remember = v ?? false),
            title: const Text('Remember my diet and this list'),
            subtitle: const Text('Edit anytime in Settings → Preferences'),
          ),
        ],
      ),
      _Step.fridge => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ChipListInput(
            fieldKey: const Key('fridge-field'),
            items: _fridge,
            hint: 'e.g. paneer, spinach, eggs',
            onChanged: (v) => setState(() => _fridge = v),
          ),
          const SizedBox(height: 4),
          Text(
            'Pantry staples (${ref.read(pantryStoreProvider).staples.join(', ')}) always count as available.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
      _Step.done => const SizedBox.shrink(),
    };
    final onNext = switch (step) {
      _Step.people => () => _answer('$_people', (q) => q.copyWith(people: _people)),
      _Step.cuisine => _nextCuisine,
      _Step.avoid => () {
        final list = AskBroPrefs.cleanList(_avoid);
        _answer(list.isEmpty ? 'Nothing' : list.join(', '), (q) => q.copyWith(avoid: list));
      },
      _Step.fridge => () {
        final list = AskBroPrefs.cleanList(_fridge);
        _answer(list.isEmpty ? 'Nothing special' : list.join(', '), (q) => q.copyWith(onHand: list));
      },
      _ => null,
    };
    final typed = step.index <= _Step.meal.index;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        body,
        const SizedBox(height: 8),
        _skipRow(onNext: onNext, nextLabel: step == _Step.fridge ? 'Show me' : 'Next', typed: typed),
      ],
    );
  }

  void _nextCuisine() {
    final c = _cuisine.text.trim();
    if (c.isEmpty) {
      _skip();
    } else {
      _answer(c, (q) => q.copyWith(cuisine: c));
    }
  }

  List<Widget> _results(ThemeData theme) {
    final staples = ref.read(pantryStoreProvider).staples;
    return [
      const BroBubble("Alright, here's what Bro's got 👇"),
      FutureBuilder<List<Recipe>>(
        key: ValueKey('saved-run-$_run'),
        future: ref.read(databaseProvider).activeRecipes(),
        builder: (context, snap) {
          if (!snap.hasData) {
            return const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator());
          }
          return SavedSuggestions(
            query: _q,
            ranked: rankSaved(_q, snap.data!, staples: staples),
          );
        },
      ),
      const SizedBox(height: 8),
      BroIdeas(key: ValueKey('ideas-run-$_run'), query: _q, staples: staples),
      const SizedBox(height: 16),
      OutlinedButton.icon(
        onPressed: () => setState(_reset),
        icon: const Icon(Icons.refresh),
        label: const Text('Ask again'),
      ),
    ];
  }
}
