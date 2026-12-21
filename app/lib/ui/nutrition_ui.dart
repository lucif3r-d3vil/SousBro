import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/recipe.dart';
import '../grocery/grocery_names.dart';
import '../nutrition/estimate.dart';
import '../nutrition/foods.dart';
import '../nutrition/nutrition_providers.dart';
import '../nutrition/resolver.dart';
import '../providers.dart';
import 'ingredient_icon.dart';
import 'recipe_chips.dart';

/// "320", "1 250": whole kcal.
String formatKcal(double kcal) {
  final s = kcal.round().toString();
  return s.length <= 3 ? s : '${s.substring(0, s.length - 3)} ${s.substring(s.length - 3)}';
}

/// "12 g", "0.4 g".
String formatGrams(double g) => g >= 10 || g == 0 ? '${g.round()} g' : '${g.toStringAsFixed(1)} g';

/// The estimate for [recipe] at [factor], or null when nutrition is off or still loading.
RecipeEstimate? watchEstimate(WidgetRef ref, Recipe recipe, {double factor = 1}) {
  if (!ref.watch(showNutritionProvider)) return null;
  return ref.watch(nutritionResolverProvider)?.estimate(recipe, factor: factor);
}

/// Long-press on an ingredient: its emoji and its nutrition match, whichever are switched on.
Future<void> ingredientLongPress(BuildContext context, WidgetRef ref, String name) async {
  final emoji = ref.read(showEmojisProvider), nutrition = ref.read(showNutritionProvider);
  if (emoji && !nutrition) return editIngredientEmoji(context, ref, name);
  if (nutrition && !emoji) return showNutritionMatchSheet(context, ref, name);
  if (!emoji && !nutrition) return;
  final pick = await showModalBottomSheet<int>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.emoji_emotions_outlined),
            title: const Text('Emoji'),
            onTap: () => Navigator.pop(context, 0),
          ),
          ListTile(
            leading: const Icon(Icons.restaurant_outlined),
            title: const Text('Nutrition match'),
            onTap: () => Navigator.pop(context, 1),
          ),
        ],
      ),
    ),
  );
  if (!context.mounted || pick == null) return;
  return pick == 0 ? editIngredientEmoji(context, ref, name) : showNutritionMatchSheet(context, ref, name);
}

String _sourceLabel(MatchSource s) => switch (s) {
  MatchSource.user => 'Your choice',
  MatchSource.offline => 'Matched by name',
  MatchSource.ai => 'Picked by AI from the table',
  MatchSource.none => 'No match: left out of the estimate',
};

/// "Nutrition match" for one ingredient name: see it, pick another food, leave it out, or go
/// back to the automatic match. Remembered for this name in every recipe.
Future<void> showNutritionMatchSheet(BuildContext context, WidgetRef ref, String name) async {
  final resolver = ref.read(nutritionResolverProvider);
  if (resolver == null) return;
  final key = nutritionKey(name);
  if (key.isEmpty) return;
  final db = ref.read(databaseProvider);
  final result = await showModalBottomSheet<_MatchChoice>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => _MatchSheet(name: name, resolver: resolver),
  );
  switch (result) {
    case null:
      return;
    case _Pick(:final food):
      await db.setNutritionMatch(key, food?.id, source: 'user');
    case _Reset():
      await db.clearNutritionMatch(key);
  }
}

sealed class _MatchChoice {
  const _MatchChoice();
}

class _Pick extends _MatchChoice {
  const _Pick(this.food);
  final Food? food;
}

class _Reset extends _MatchChoice {
  const _Reset();
}

class _MatchSheet extends StatefulWidget {
  const _MatchSheet({required this.name, required this.resolver});
  final String name;
  final NutritionResolver resolver;

  @override
  State<_MatchSheet> createState() => _MatchSheetState();
}

class _MatchSheetState extends State<_MatchSheet> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  List<Food> _results() {
    final table = widget.resolver.table;
    final q = _query.text.trim().toLowerCase();
    if (q.isEmpty) return table.shortlist(widget.name, max: 12);
    bool hit(Food f) =>
        f.name.contains(q) || f.synonyms.any((s) => s.toLowerCase().contains(q)) || f.description.toLowerCase().contains(q);
    return [for (final f in table.foods) if (hit(f)) f].take(40).toList();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (current, source) = widget.resolver.resolve(widget.name);
    final results = _results();
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 12 + MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Nutrition match for "${displayName(widget.name)}"', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(current?.matchLabel ?? 'No match', style: theme.textTheme.bodyLarge),
            Text(
              '${_sourceLabel(source)}. A change applies to this ingredient in every recipe.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _query,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search foods',
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final f in results)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(f.matchLabel),
                      subtitle: Text('${formatKcal(f.per100g.kcal)} kcal per 100 g'),
                      trailing: f.id == current?.id ? const Icon(Icons.check) : null,
                      onTap: () => Navigator.pop(context, _Pick(f)),
                    ),
                  if (results.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text('No food in the table matches that.', style: theme.textTheme.bodyMedium),
                    ),
                ],
              ),
            ),
            const Divider(),
            Wrap(
              spacing: 8,
              children: [
                TextButton(onPressed: () => Navigator.pop(context, const _Pick(null)), child: const Text('Leave it out')),
                TextButton(onPressed: () => Navigator.pop(context, const _Reset()), child: const Text('Automatic')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The recipe page's nutrition card: per serving or whole recipe, at the stepper's scale.
/// Showing it is what lets the AI match leftover ingredients (once per recipe and app run).
class NutritionCard extends ConsumerStatefulWidget {
  const NutritionCard({super.key, required this.recipe, required this.factor});
  final Recipe recipe;
  final double factor;

  @override
  ConsumerState<NutritionCard> createState() => _NutritionCardState();
}

class _NutritionCardState extends ConsumerState<NutritionCard> {
  bool _whole = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(aiMatchRunnerProvider).run(widget.recipe);
    });
  }

  @override
  Widget build(BuildContext context) {
    final e = watchEstimate(ref, widget.recipe, factor: widget.factor);
    if (e == null || e.lines.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final perServing = e.perServing;
    final whole = _whole || perServing == null;
    final m = whole ? e.total : perServing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          icon: Icons.local_fire_department_outlined,
          title: 'Nutrition',
          trailing: perServing == null || !e.enough
              ? null
              : SegmentedButton<bool>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                  segments: const [
                    ButtonSegment(value: false, label: Text('Serving')),
                    ButtonSegment(value: true, label: Text('Recipe')),
                  ],
                  selected: {_whole},
                  onSelectionChanged: (s) => setState(() => _whole = s.first),
                ),
        ),
        const SizedBox(height: 8),
        Card(
          margin: EdgeInsets.zero,
          child: Theme(
            data: theme.copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              key: const ValueKey('nutrition-card'),
              tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              title: e.enough
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${formatKcal(m.kcal)} kcal ${whole ? 'whole recipe' : 'per serving'}',
                          style: theme.textTheme.titleLarge,
                        ),
                        const SizedBox(height: 6),
                        MacroRow(macros: m),
                      ],
                    )
                  : Text('Not enough data', style: theme.textTheme.titleMedium),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(e.coverageLabel, style: theme.textTheme.bodySmall),
              ),
              children: [
                for (final l in e.lines) _LineRow(line: l),
                const SizedBox(height: 8),
                Text(
                  'An estimate from USDA FoodData Central, not a lab value. '
                  'Long-press an ingredient to change its match.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Protein, carbs, fat and fibre in grams, with a neutral energy split bar.
class MacroRow extends StatelessWidget {
  const MacroRow({super.key, required this.macros, this.fibre = true});
  final Macros macros;
  final bool fibre;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final split = macroSplit(macros);
    final base = theme.colorScheme.onSurfaceVariant;
    final shades = [base.withValues(alpha: 0.9), base.withValues(alpha: 0.55), base.withValues(alpha: 0.25)];
    Widget item(String label, double g, Color? dot) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (dot != null) ...[
          Container(width: 8, height: 8, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
          const SizedBox(width: 4),
        ],
        Text('$label ${formatGrams(g)}', style: theme.textTheme.bodyMedium),
      ],
    );
    final hasSplit = split.protein + split.carbs + split.fat > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 4,
          children: [
            item('Protein', macros.protein, shades[0]),
            item('Carbs', macros.carbs, shades[1]),
            item('Fat', macros.fat, shades[2]),
            if (fibre) item('Fibre', macros.fibre, null),
          ],
        ),
        if (hasSplit) ...[
          const SizedBox(height: 6),
          Semantics(
            label:
                'Energy from protein ${(split.protein * 100).round()}%, carbs ${(split.carbs * 100).round()}%, '
                'fat ${(split.fat * 100).round()}%',
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: SizedBox(
                height: 6,
                child: Row(
                  children: [
                    for (final (i, v) in [split.protein, split.carbs, split.fat].indexed)
                      if (v > 0) Expanded(flex: (v * 1000).round().clamp(1, 1000), child: ColoredBox(color: shades[i])),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _LineRow extends ConsumerWidget {
  const _LineRow({required this.line});
  final LineEstimate line;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final i = line.ingredient;
    final (detail, value) = switch (line.status) {
      LineStatus.counted => (line.food!.matchLabel, '${formatGrams(line.grams)} · ${formatKcal(line.macros.kcal)} kcal'),
      LineStatus.negligible => ('A pinch: too little to count', ''),
      LineStatus.toTaste => ('No amount (to taste): not counted', ''),
      LineStatus.removed => ('Strained or taken out before eating: not counted', ''),
      LineStatus.unmatched => ('No match: not counted', ''),
      LineStatus.noAmount => ("${line.food!.matchLabel}. Couldn't weigh this amount: not counted", ''),
    };
    return InkWell(
      onTap: () => showNutritionMatchSheet(context, ref, i.item),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(i.raw, style: theme.textTheme.bodyMedium),
                  Text(detail, style: theme.textTheme.bodySmall),
                ],
              ),
            ),
            if (value.isNotEmpty) ...[
              const SizedBox(width: 8),
              Text(value, style: theme.textTheme.bodySmall),
            ],
          ],
        ),
      ),
    );
  }
}

/// One line for cook mode: "≈ 320 kcal per serving · Estimate · based on 9 of 11 ingredients".
class NutritionSummaryLine extends ConsumerWidget {
  const NutritionSummaryLine({super.key, required this.recipe, required this.factor});
  final Recipe recipe;
  final double factor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final e = watchEstimate(ref, recipe, factor: factor);
    if (e == null || e.lines.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final per = e.perServing;
    final text = !e.enough
        ? 'Nutrition: not enough data'
        : per != null
        ? '≈ ${formatKcal(per.kcal)} kcal per serving · P ${formatGrams(per.protein)} · C ${formatGrams(per.carbs)} · F ${formatGrams(per.fat)}'
        : '≈ ${formatKcal(e.total.kcal)} kcal in all · P ${formatGrams(e.total.protein)} · C ${formatGrams(e.total.carbs)} · F ${formatGrams(e.total.fat)}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text, style: theme.textTheme.bodyMedium),
          Text(e.coverageLabel, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}
