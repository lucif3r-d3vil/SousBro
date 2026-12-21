import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../cook/cook_timers.dart';
import '../../cook/cook_view.dart';
import '../../cook/timer_parse.dart';
import '../../data/recipe.dart';
import '../../data/translation.dart';
import '../../providers.dart';
import '../format.dart';
import '../recipe_detail_screen.dart' show LanguageToggle;
import '../ingredient_icon.dart';
import '../nutrition_ui.dart';
import 'scale_controls.dart';
import 'timer_bar.dart';

/// Cook mode: big ingredients to tick off, one step per screen, tap-to-start timers. The
/// screen stays on while it's open.
class CookModeScreen extends ConsumerWidget {
  const CookModeScreen({super.key, required this.recipeId, this.lang});
  final String recipeId;

  /// The language to start in (null: the auto-translate language if there is one, else the original).
  final String? lang;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recipe = ref.watch(recipeProvider(recipeId));
    return recipe.when(
      loading: () => const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (e, _) => Scaffold(
        appBar: AppBar(),
        body: Center(child: Text("Couldn't load this recipe: $e")),
      ),
      data: (r) => r == null || r.deletedAt != null
          ? Scaffold(
              appBar: AppBar(),
              body: const Center(child: Text('This recipe is no longer on this device.')),
            )
          : CookModeView(recipe: r, lang: lang),
    );
  }
}

class CookModeView extends ConsumerStatefulWidget {
  const CookModeView({super.key, required this.recipe, this.lang});
  final Recipe recipe;
  final String? lang;

  @override
  ConsumerState<CookModeView> createState() => _CookModeViewState();
}

class _CookModeViewState extends ConsumerState<CookModeView> with WidgetsBindingObserver {
  final _ticked = <String>{};
  int _step = 0;
  String? _lang;
  bool _langPicked = false;
  bool? _exactOk;
  bool _hintDismissed = false;
  StreamSubscription<CookTimer>? _doneSub;
  late final Future<void> Function(bool) _keepOn;

  Recipe get recipe => widget.recipe;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.lang != null) {
      _lang = widget.lang;
      _langPicked = true;
    }
    _keepOn = ref.read(keepScreenOnProvider);
    _keepOn(true);
    _doneSub = ref.read(cookTimersProvider.notifier).done.listen((t) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Timer done: ${t.label} (step ${t.step + 1})')));
    });
    if (ref.read(cookTimersProvider).isNotEmpty) _checkExact();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _doneSub?.cancel();
    _keepOn(false);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // Back from the "Alarms & reminders" screen, or from the background.
    if (_exactOk != null) _checkExact();
    ref.read(cookTimersProvider.notifier).checkExpired();
  }

  Future<void> _checkExact() async {
    bool ok;
    try {
      ok = await ref.read(timerAlarmsProvider).canScheduleExact();
    } on Object {
      ok = true;
    }
    if (mounted) setState(() => _exactOk = ok);
  }

  Future<void> _startTimer(StepTimer t, int step) async {
    final alarms = ref.read(timerAlarmsProvider);
    await ref
        .read(cookTimersProvider.notifier)
        .start(label: t.label, seconds: t.seconds, recipeId: recipe.id, recipeTitle: recipe.title, step: step);
    try {
      await alarms.requestNotificationPermission();
    } on Object {
      // No platform side (tests): nothing to ask.
    }
    await _checkExact();
  }

  @override
  Widget build(BuildContext context) {
    final translations = ref.watch(translationsProvider(recipe.id)).value ?? const <RecipeTranslation>[];
    if (!_langPicked) {
      final auto = ref.read(aiSettingsStoreProvider).autoTranslateLanguage;
      _lang = translations.any((t) => t.lang == auto) ? auto : null;
    }
    final shown = translations.where((t) => t.lang == _lang).firstOrNull;
    final factor = ref.watch(recipeScaleProvider(recipe.id));
    final units = ref.watch(unitSystemProvider);
    final r = presentRecipe(shown?.applyTo(recipe) ?? recipe, factor: factor, units: units);
    final original = presentRecipe(recipe, units: units);
    final timers = ref.watch(cookTimersProvider);
    final showHint = _exactOk == false && !_hintDismissed && timers.isNotEmpty;

    return DefaultTabController(
      length: 2,
      initialIndex: r.ingredientGroups.isEmpty ? 1 : 0,
      child: Scaffold(
        appBar: AppBar(
          title: Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Ingredients'),
              Tab(text: 'Steps'),
            ],
          ),
        ),
        bottomNavigationBar: TimerBar(recipeId: recipe.id),
        body: Column(
          children: [
            if (showHint)
              MaterialBanner(
                key: const Key('exact-alarm-hint'),
                content: const Text('Timers may ring late. Allow SousBro to set alarms on time.'),
                leading: const Icon(Icons.alarm),
                actions: [
                  TextButton(onPressed: () => setState(() => _hintDismissed = true), child: const Text('Not now')),
                  TextButton(
                    onPressed: () => ref.read(timerAlarmsProvider).openExactAlarmSettings(),
                    child: const Text('Allow'),
                  ),
                ],
              ),
            if (translations.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: LanguageToggle(
                  original: languageFor(recipe.language)?.name,
                  languages: [for (final t in translations) t.lang],
                  selected: _lang,
                  onSelected: (lang) => setState(() {
                    _lang = lang;
                    _langPicked = true;
                  }),
                ),
              ),
            Expanded(
              child: TabBarView(
                children: [
                  _IngredientsTab(
                    recipe: r,
                    scaleFor: recipe,
                    ticked: _ticked,
                    onToggle: (key) => setState(() => _ticked.contains(key) ? _ticked.remove(key) : _ticked.add(key)),
                  ),
                  _StepsTab(
                    recipe: r,
                    original: original,
                    initialStep: _step,
                    timers: timers,
                    onStep: (i) => _step = i,
                    onStartTimer: _startTimer,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _IngredientsTab extends ConsumerWidget {
  const _IngredientsTab({required this.recipe, required this.scaleFor, required this.ticked, required this.onToggle});
  final Recipe recipe;

  /// The stored recipe: its servings drive the stepper.
  final Recipe scaleFor;
  final Set<String> ticked;
  final void Function(String key) onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final big = theme.textTheme.titleLarge;
    final showEmojis = ref.watch(showEmojisProvider);
    // Emojis come from the original names (a translation's names may not be in the map).
    String nameAt(int gi, int ii, Ingredient i) =>
        scaleFor.ingredientGroups.elementAtOrNull(gi)?.items.elementAtOrNull(ii)?.item ?? i.item;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        ScaleControls(recipe: scaleFor),
        if (recipe.ingredientGroups.isEmpty)
          const Padding(padding: EdgeInsets.only(top: 24), child: Text('This recipe has no ingredients listed.')),
        for (final (gi, g) in recipe.ingredientGroups.indexed) ...[
          if (g.name case final name? when name.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 20, bottom: 4),
              child: Text(name, style: theme.textTheme.titleMedium),
            )
          else
            const SizedBox(height: 12),
          for (final (ii, i) in g.items.indexed)
            _TickRow(
              key: ValueKey('ing-$gi-$ii'),
              text: [ingredientText(i), if (i.note case final n? when n.isNotEmpty) n].join(', '),
              ticked: ticked.contains('$gi-$ii'),
              style: big,
              onTap: () => onToggle('$gi-$ii'),
              leading: showEmojis ? IngredientIconView(name: nameAt(gi, ii, i), size: 26) : null,
              onLongPress: () => ingredientLongPress(context, ref, nameAt(gi, ii, i)),
            ),
        ],
        if (recipe.ingredientGroups.isNotEmpty)
          NutritionSummaryLine(recipe: scaleFor, factor: ref.watch(recipeScaleProvider(scaleFor.id))),
      ],
    );
  }
}

class _TickRow extends StatelessWidget {
  const _TickRow({
    super.key,
    required this.text,
    required this.ticked,
    required this.style,
    required this.onTap,
    this.leading,
    this.onLongPress,
  });
  final String text;
  final bool ticked;
  final TextStyle? style;
  final VoidCallback onTap;

  /// The ingredient's emoji, when emojis are on.
  final Widget? leading;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(ticked ? Icons.check_circle : Icons.circle_outlined, size: 28, color: ticked ? muted : null),
            const SizedBox(width: 10),
            if (leading case final l?) ...[Opacity(opacity: ticked ? 0.4 : 1, child: l), const SizedBox(width: 8)],
            Expanded(
              child: Text(
                text,
                style: style?.copyWith(
                  decoration: ticked ? TextDecoration.lineThrough : null,
                  color: ticked ? muted : null,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StepsTab extends StatefulWidget {
  const _StepsTab({
    required this.recipe,
    required this.original,
    required this.initialStep,
    required this.timers,
    required this.onStep,
    required this.onStartTimer,
  });
  final Recipe recipe;

  /// Untranslated steps: timers are found there when the translation hides them.
  final Recipe original;
  final int initialStep;
  final List<CookTimer> timers;
  final void Function(int step) onStep;
  final Future<void> Function(StepTimer timer, int step) onStartTimer;

  @override
  State<_StepsTab> createState() => _StepsTabState();
}

class _StepsTabState extends State<_StepsTab> {
  late final PageController _pages = PageController(initialPage: widget.initialStep);
  late int _index = widget.initialStep;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _go(int i) => _pages.animateToPage(i, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);

  List<StepTimer> _timersFor(int i) {
    final step = widget.recipe.steps[i];
    var found = parseTimers(step.text);
    if (found.isEmpty && i < widget.original.steps.length) found = parseTimers(widget.original.steps[i].text);
    final sec = step.timerSec ?? 0;
    if (found.isEmpty && sec > 0) found = [StepTimer(seconds: sec, label: formatDuration(sec), start: 0, end: 0)];
    return found;
  }

  @override
  Widget build(BuildContext context) {
    final steps = widget.recipe.steps;
    if (steps.isEmpty) return const Center(child: Text('This recipe has no steps.'));
    final theme = Theme.of(context);
    final last = _index == steps.length - 1;
    return Column(
      children: [
        Expanded(
          child: PageView.builder(
            controller: _pages,
            itemCount: steps.length,
            onPageChanged: (i) {
              setState(() => _index = i);
              widget.onStep(i);
            },
            itemBuilder: (context, i) => ListView(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
              children: [
                Text('Step ${i + 1} of ${steps.length}', style: theme.textTheme.titleMedium),
                const SizedBox(height: 16),
                Text(steps[i].text, style: theme.textTheme.headlineSmall?.copyWith(height: 1.35)),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final t in _timersFor(i))
                      if (widget.timers
                          .where((c) => c.step == i && c.label == t.label && c.recipeId == widget.recipe.id)
                          .isNotEmpty)
                        Chip(avatar: const Icon(Icons.timer, size: 20), label: Text('${t.label} · running'))
                      else
                        ActionChip(
                          avatar: const Icon(Icons.play_arrow, size: 20),
                          label: Text(t.label),
                          tooltip: 'Start a ${t.label} timer',
                          onPressed: () => widget.onStartTimer(t, i),
                        ),
                  ],
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                  onPressed: _index > 0 ? () => _go(_index - 1) : null,
                  icon: const Icon(Icons.arrow_back),
                  label: const Text('Back'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                  onPressed: last ? () => Navigator.of(context).maybePop() : () => _go(_index + 1),
                  icon: Icon(last ? Icons.check : Icons.arrow_forward),
                  label: Text(last ? 'Done' : 'Next'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
