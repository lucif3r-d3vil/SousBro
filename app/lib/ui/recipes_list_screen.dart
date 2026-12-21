import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';

import '../cookbooks/sort_filter.dart';
import '../data/diet_mark.dart';
import '../data/recipe.dart';
import '../grocery/ingredient_emoji.dart';
import '../import/import_panel.dart';
import '../discover/discover_providers.dart';
import '../nutrition/nutrition_providers.dart';
import '../providers.dart';
import 'cookbooks/cookbook_widgets.dart';
import 'cookbooks/cookbooks_strip.dart';
import 'cookbooks/recipe_filter_bar.dart';
import 'imports_screen.dart';
import '../theme/brand.dart';
import 'format.dart';
import 'nutrition_ui.dart';
import 'recipe_chips.dart';
import 'recipe_image.dart';

/// The SousBro icon's size in the home screen header; the wordmark scales with it.
const homeLockupIcon = 40.0;

/// The official horizontal lockup in the home header, its icon [homeLockupIcon] tall in every
/// theme (~170dp wide: fits beside the actions on a 320dp screen).
///
/// The on-dark lockup is the same artwork on a Charcoal plate with a 24-unit margin (icon 72 of
/// 120 units). It is shown cropped to a thin rim of that plate: the asset itself is unchanged.
class HomeLockup extends StatelessWidget {
  const HomeLockup({super.key, required this.dark});
  final bool dark;

  // Units of the lockup SVGs (branding/svg/lockup-horizontal*.svg).
  static const _icon = 72.0, _width = 297.196, _plate = 24.0, _rim = 6.0;

  @override
  Widget build(BuildContext context) {
    const scale = homeLockupIcon / _icon;
    if (!dark) {
      return SvgPicture.asset(Brand.lockupAsset, height: homeLockupIcon, semanticsLabel: 'SousBro');
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        width: (_width + 2 * _rim) * scale,
        height: (_icon + 2 * _rim) * scale,
        child: OverflowBox(
          maxWidth: (_width + 2 * _plate) * scale,
          maxHeight: (_icon + 2 * _plate) * scale,
          child: SvgPicture.asset(
            Brand.lockupOnDarkAsset,
            height: (_icon + 2 * _plate) * scale,
            semanticsLabel: 'SousBro',
          ),
        ),
      ),
    );
  }
}

class RecipesListScreen extends ConsumerStatefulWidget {
  const RecipesListScreen({super.key});

  @override
  ConsumerState<RecipesListScreen> createState() => _RecipesListScreenState();
}

class _RecipesListScreenState extends ConsumerState<RecipesListScreen> {
  String _query = '';
  RecipeFilter _filter = const RecipeFilter();

  /// Long-press selection (multi-select), by recipe id.
  final _selected = <String>{};

  void _toggle(String id) => setState(() => _selected.contains(id) ? _selected.remove(id) : _selected.add(id));

  Future<void> _addSelectedToCookbooks() async {
    final picked = await showCookbookPicker(
      context,
      selected: const {},
      title: 'Add ${_selected.length == 1 ? '1 recipe' : '${_selected.length} recipes'} to…',
      action: 'Add',
      showRecent: false,
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    await ref.read(databaseProvider).addToCookbooks(_selected, picked);
    if (!mounted) return;
    final n = _selected.length;
    setState(_selected.clear);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Added ${n == 1 ? '1 recipe' : '$n recipes'} to ${picked.length == 1 ? '1 cookbook' : '${picked.length} cookbooks'}.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final recipes = ref.watch(recipesProvider(_query));
    final selecting = _selected.isNotEmpty;
    final search = PreferredSize(
      preferredSize: const Size.fromHeight(64),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: SearchBar(
          hintText: 'Search recipes or ingredients',
          leading: const Icon(Icons.search),
          elevation: const WidgetStatePropertyAll(0),
          onChanged: (q) => setState(() => _query = q.trim()),
        ),
      ),
    );
    return PopScope(
      canPop: !selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(_selected.clear);
      },
      child: Scaffold(
        appBar: selecting
            ? AppBar(
                leading: IconButton(
                  tooltip: 'Cancel selection',
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(_selected.clear),
                ),
                title: Text('${_selected.length} selected'),
                actions: [
                  IconButton(
                    tooltip: 'Select all',
                    icon: const Icon(Icons.select_all),
                    onPressed: () => setState(() {
                      final all = recipes.value ?? const <RecipeSummary>[];
                      _selected.addAll([
                        for (final r in all)
                          if (_filter.matches(r)) r.id,
                      ]);
                    }),
                  ),
                  IconButton(
                    tooltip: 'Add to cookbook',
                    icon: const Icon(Icons.library_add_outlined),
                    onPressed: _addSelectedToCookbooks,
                  ),
                ],
                bottom: search,
              )
            : AppBar(
                title: HomeLockup(dark: isDark),
                actions: [
                  if (ref.watch(showDiscoverProvider))
                    IconButton(
                      key: const Key('home-discover'),
                      tooltip: 'Discover',
                      icon: const Icon(Icons.explore_outlined),
                      onPressed: () => context.push('/discover'),
                    ),
                  const ImportsButton(),
                  IconButton(
                    tooltip: 'Settings',
                    icon: const Icon(Icons.settings_outlined),
                    onPressed: () => context.push('/settings'),
                  ),
                ],
                bottom: search,
              ),
        floatingActionButton: selecting
            ? null
            : FloatingActionButton.extended(
                onPressed: () => showPasteLinkSheet(context),
                icon: const Icon(Icons.add_link),
                label: const Text('Paste link'),
              ),
        body: recipes.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(child: Text("Couldn't load recipes: $e")),
          data: (all) {
            if (all.isEmpty) return _query.isEmpty ? const _EmptyState() : _NoMatches(query: _query);
            final list = sortAndFilter(all, filter: _filter);
            final header = <Widget>[
              if (_query.isEmpty && !selecting) const CookbooksStrip(),
              RecipeFilterBar(recipes: all, filter: _filter, onChanged: (f) => setState(() => _filter = f)),
              if (list.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(32),
                  child: Text('No recipes match these filters.', textAlign: TextAlign.center),
                ),
            ];
            return ListView.builder(
              padding: const EdgeInsets.only(bottom: 96),
              itemCount: header.length + list.length,
              itemBuilder: (context, i) {
                if (i < header.length) return header[i];
                final r = list[i - header.length];
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                  child: RecipeCard(
                    recipe: r,
                    selected: _selected.contains(r.id),
                    onTap: selecting ? () => _toggle(r.id) : null,
                    onLongPress: () => _toggle(r.id),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

/// A recipe in a list (home, cookbooks). With [onLongPress] it can be selected.
class RecipeCard extends StatelessWidget {
  const RecipeCard({super.key, required this.recipe, this.selected = false, this.onTap, this.onLongPress});
  final RecipeSummary recipe;
  final bool selected;

  /// Defaults to opening the recipe.
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final source = sourceLabel(recipe.sourcePlatform, recipe.sourceUrl);
    final mark = DietMark.fromKey(recipe.dietMark) ?? inferDietMarkFromNames(recipe.ingredientNames);
    return Card(
      color: selected ? theme.colorScheme.secondaryContainer : null,
      shape: selected
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: theme.colorScheme.primary, width: 2),
            )
          : null,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap ?? () => context.push('/recipe/${recipe.id}'),
        onLongPress: onLongPress,
        child: Row(
          children: [
            SizedBox(
              width: 104,
              height: 104,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Hero(
                    tag: 'recipe-image-${recipe.id}',
                    child: RecipeImage(
                      url: recipe.imageUrl,
                      imagePath: recipe.imagePath,
                      emoji: mainEmoji(recipe.title, recipe.ingredientNames),
                    ),
                  ),
                  if (selected)
                    ColoredBox(
                      color: theme.colorScheme.primary.withValues(alpha: 0.45),
                      child: Icon(Icons.check_circle, color: theme.colorScheme.onPrimary, size: 36),
                    )
                  else if (recipe.favourite)
                    const Positioned(
                      right: 6,
                      top: 6,
                      child: Icon(
                        Icons.favorite,
                        size: 18,
                        color: Colors.white,
                        semanticLabel: 'Favourite',
                        shadows: [Shadow(blurRadius: 4, color: Colors.black54)],
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      recipe.title,
                      style: theme.textTheme.titleMedium,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
                    RecipeChips(
                      compact: true,
                      mark: mark,
                      minutes: recipe.totalMin,
                      servings: recipe.servings,
                      cuisine: recipe.cuisine,
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (source != null) _SmallChip(icon: Icons.link, label: source),
                        if (recipe.sourceAuthor case final author?)
                          _SmallChip(icon: Icons.person_outline, label: author),
                        _KcalChip(recipeId: recipe.id),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "≈ 320 kcal / serving": only with enough coverage, and both nutrition switches on.
class _KcalChip extends ConsumerWidget {
  const _KcalChip({required this.recipeId});
  final String recipeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(showKcalOnCardsProvider)) return const SizedBox.shrink();
    final e = ref.watch(recipeEstimatesProvider)[recipeId];
    if (e == null || !e.enough) return const SizedBox.shrink();
    final per = e.perServing;
    return _SmallChip(
      icon: Icons.local_fire_department_outlined,
      label: per != null ? '≈ ${formatKcal(per.kcal)} kcal / serving' : '≈ ${formatKcal(e.total.kcal)} kcal in all',
    );
  }
}

class _SmallChip extends StatelessWidget {
  const _SmallChip({required this.icon, required this.label});
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Chip(
    avatar: Icon(icon, size: 14),
    label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    visualDensity: VisualDensity.compact,
    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    padding: EdgeInsets.zero,
  );
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SvgPicture.asset(Brand.markAsset, width: 112, height: 112, semanticsLabel: 'SousBro'),
            const SizedBox(height: 28),
            Text(
              'Share a recipe from Instagram, YouTube or any site',
              style: theme.textTheme.headlineSmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Use your phone\'s Share button and pick SousBro, or paste a link below.',
              style: theme.textTheme.bodyMedium,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _NoMatches extends StatelessWidget {
  const _NoMatches({required this.query});
  final String query;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Text('No recipes match “$query”.', style: Theme.of(context).textTheme.bodyLarge),
    ),
  );
}

/// Paste-a-link flow inside the app: ask for the URL, then show the import panel.
Future<void> showPasteLinkSheet(BuildContext context) async {
  final clip = await Clipboard.getData(Clipboard.kTextPlain);
  if (!context.mounted) return;
  final initial = extractFirstUrl(clip?.text ?? '') ?? '';
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => Padding(
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + MediaQuery.viewInsetsOf(sheetContext).bottom),
      child: _PasteLinkFlow(
        initialUrl: initial,
        onResult: (id) {
          Navigator.of(sheetContext).pop();
          context.push('/import/$id');
        },
        onClose: () => Navigator.of(sheetContext).pop(),
      ),
    ),
  );
}

class _PasteLinkFlow extends StatefulWidget {
  const _PasteLinkFlow({required this.initialUrl, required this.onResult, required this.onClose});
  final String initialUrl;

  /// The import ended: its inbox id, for the result screen (review editor or error).
  final void Function(String importId) onResult;
  final VoidCallback onClose;

  @override
  State<_PasteLinkFlow> createState() => _PasteLinkFlowState();
}

class _PasteLinkFlowState extends State<_PasteLinkFlow> {
  late final _controller = TextEditingController(text: widget.initialUrl);
  String? _url;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final url = extractFirstUrl(_controller.text);
    setState(() {
      _url = url;
      _error = url == null ? 'Paste a link that starts with http:// or https://' : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_url case final url?) {
      return ImportPanel(url: url, onClose: widget.onClose, onResult: widget.onResult);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Import a recipe', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 16),
        TextField(
          controller: _controller,
          autofocus: widget.initialUrl.isEmpty,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.go,
          onSubmitted: (_) => _submit(),
          decoration: InputDecoration(labelText: 'Recipe link', hintText: 'https://…', errorText: _error),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: FilledButton(onPressed: _submit, child: const Text('Import')),
        ),
      ],
    );
  }
}
