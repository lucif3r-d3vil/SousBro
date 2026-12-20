import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/recipe.dart';
import '../providers.dart';
import '../theme/brand.dart';
import 'format.dart';
import 'recipe_image.dart';

class RecipeDetailScreen extends ConsumerWidget {
  const RecipeDetailScreen({super.key, required this.recipeId});
  final String recipeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recipe = ref.watch(recipeProvider(recipeId));
    return recipe.when(
      loading: () => const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (e, _) => Scaffold(
        appBar: AppBar(),
        body: Center(child: Text("Couldn't load this recipe: $e")),
      ),
      data: (r) => r == null
          ? Scaffold(
              appBar: AppBar(),
              body: const Center(child: Text('This recipe is no longer on this device.')),
            )
          : _RecipeView(recipe: r),
    );
  }
}

class _RecipeView extends StatelessWidget {
  const _RecipeView({required this.recipe});
  final Recipe recipe;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = recipe;
    final meta = [
      if (r.servings case final s?) 'Serves ${formatQuantity(s)}',
      if (r.totalMin ?? _sum(r.prepMin, r.cookMin) case final t?) '$t min',
    ];
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            pinned: true,
            expandedHeight: 260,
            flexibleSpace: FlexibleSpaceBar(
              background: Hero(
                tag: 'recipe-image-${r.id}',
                child: RecipeImage(url: r.imageUrl, iconSize: 64),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 48),
            sliver: SliverList.list(
              children: [
                if (r.needsCheck) ...[_CheckImportBanner(method: r.extractionMethod!), const SizedBox(height: 16)],
                Text(r.title, style: theme.textTheme.headlineMedium),
                const SizedBox(height: 8),
                _SourceRow(recipe: r),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(meta.join('  ·  '), style: theme.textTheme.bodyMedium),
                ],
                if (r.description case final d? when d.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(d, style: theme.textTheme.bodyLarge),
                ],
                if (r.ingredientGroups.isNotEmpty) ...[
                  const SizedBox(height: 28),
                  Text('Ingredients', style: theme.textTheme.titleLarge),
                  for (final g in r.ingredientGroups) _IngredientGroupView(group: g),
                ],
                if (r.steps.isNotEmpty) ...[
                  const SizedBox(height: 28),
                  Text('Steps', style: theme.textTheme.titleLarge),
                  const SizedBox(height: 8),
                  for (final (i, s) in r.steps.indexed) _StepView(number: i + 1, step: s),
                ],
                if (r.notes case final n? when n.isNotEmpty) ...[
                  const SizedBox(height: 28),
                  Text('Notes', style: theme.textTheme.titleLarge),
                  const SizedBox(height: 8),
                  Text(n, style: theme.textTheme.bodyLarge),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  static int? _sum(int? a, int? b) => (a == null && b == null) ? null : (a ?? 0) + (b ?? 0);
}

class _CheckImportBanner extends StatelessWidget {
  const _CheckImportBanner({required this.method});
  final String method;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final how = method == 'video' ? 'from a video' : 'by AI';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: theme.colorScheme.tertiaryContainer, borderRadius: BorderRadius.circular(12)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.fact_check_outlined, color: theme.colorScheme.onTertiaryContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  const TextSpan(
                    text: 'Check this import. ',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  TextSpan(text: 'This recipe was read $how, so double-check quantities and steps.'),
                ],
              ),
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onTertiaryContainer),
            ),
          ),
        ],
      ),
    );
  }
}

/// Creator and source link: always shown, attribution is never dropped.
class _SourceRow extends StatelessWidget {
  const _SourceRow({required this.recipe});
  final Recipe recipe;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final site = sourceLabel(recipe.sourcePlatform, recipe.sourceUrl);
    final by = [?recipe.sourceAuthor, ?site].join(' · ');
    final url = recipe.sourceUrl == null ? null : Uri.tryParse(recipe.sourceUrl!);
    return Row(
      children: [
        if (by.isNotEmpty)
          Flexible(
            child: Text(by, style: theme.textTheme.bodyMedium, overflow: TextOverflow.ellipsis),
          ),
        if (url != null)
          TextButton.icon(
            onPressed: () => launchUrl(url, mode: LaunchMode.externalApplication),
            icon: const Icon(Icons.open_in_new, size: 16),
            label: const Text('Source'),
          ),
      ],
    );
  }
}

class _IngredientGroupView extends StatelessWidget {
  const _IngredientGroupView({required this.group});
  final IngredientGroup group;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (group.name case final name? when name.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 4),
            child: Text(name, style: theme.textTheme.titleMedium),
          )
        else
          const SizedBox(height: 8),
        for (final i in group.items)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 8, right: 10),
                  child: CircleAvatar(radius: 3, backgroundColor: Brand.herb),
                ),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(text: ingredientText(i)),
                        if (i.note case final note? when note.isNotEmpty)
                          TextSpan(
                            text: ', $note',
                            style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                          ),
                      ],
                    ),
                    style: theme.textTheme.bodyLarge,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _StepView extends StatelessWidget {
  const _StepView({required this.number, required this.step});
  final int number;
  final RecipeStep step;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 14,
            backgroundColor: theme.colorScheme.primary,
            foregroundColor: theme.colorScheme.onPrimary,
            child: Text('$number', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(step.text, style: theme.textTheme.bodyLarge)),
        ],
      ),
    );
  }
}
