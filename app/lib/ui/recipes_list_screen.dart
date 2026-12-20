import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';

import '../data/recipe.dart';
import '../import/import_panel.dart';
import '../providers.dart';
import '../theme/brand.dart';
import 'format.dart';
import 'recipe_image.dart';

class RecipesListScreen extends ConsumerStatefulWidget {
  const RecipesListScreen({super.key});

  @override
  ConsumerState<RecipesListScreen> createState() => _RecipesListScreenState();
}

class _RecipesListScreenState extends ConsumerState<RecipesListScreen> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final recipes = ref.watch(recipesProvider(_query));
    return Scaffold(
      appBar: AppBar(
        title: SvgPicture.asset(
          isDark ? Brand.lockupOnDarkAsset : Brand.lockupAsset,
          height: 32,
          semanticsLabel: 'SousBro',
        ),
        actions: [
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => context.push('/settings'),
          ),
        ],
        bottom: PreferredSize(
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
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => showPasteLinkSheet(context),
        icon: const Icon(Icons.add_link),
        label: const Text('Paste link'),
      ),
      body: recipes.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text("Couldn't load recipes: $e")),
        data: (list) {
          if (list.isEmpty) return _query.isEmpty ? const _EmptyState() : _NoMatches(query: _query);
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
            itemCount: list.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (context, i) => _RecipeCard(recipe: list[i]),
          );
        },
      ),
    );
  }
}

class _RecipeCard extends StatelessWidget {
  const _RecipeCard({required this.recipe});
  final RecipeSummary recipe;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final source = sourceLabel(recipe.sourcePlatform, recipe.sourceUrl);
    return Card(
      child: InkWell(
        onTap: () => context.push('/recipe/${recipe.id}'),
        child: Row(
          children: [
            SizedBox(
              width: 104,
              height: 104,
              child: Hero(
                tag: 'recipe-image-${recipe.id}',
                child: RecipeImage(url: recipe.imageUrl, imagePath: recipe.imagePath),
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
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (source != null) _SmallChip(icon: Icons.link, label: source),
                        if (recipe.sourceAuthor case final author?)
                          _SmallChip(icon: Icons.person_outline, label: author),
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
        onReview: (recipe) {
          Navigator.of(sheetContext).pop();
          context.push('/review', extra: recipe);
        },
        onOpenSettings: () {
          Navigator.of(sheetContext).pop();
          context.push('/settings');
        },
        onClose: () => Navigator.of(sheetContext).pop(),
      ),
    ),
  );
}

class _PasteLinkFlow extends StatefulWidget {
  const _PasteLinkFlow({
    required this.initialUrl,
    required this.onReview,
    required this.onOpenSettings,
    required this.onClose,
  });
  final String initialUrl;

  /// The imported recipe, not saved yet: the review screen saves it.
  final void Function(Recipe recipe) onReview;
  final VoidCallback onOpenSettings;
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
      return ImportPanel(
        url: url,
        onClose: widget.onClose,
        onOpenSettings: widget.onOpenSettings,
        saveOnSuccess: false,
        keepAliveInBackground: true,
        successBuilder: (context, imported) {
          // Hand over to the review screen once the frame is done.
          WidgetsBinding.instance.addPostFrameCallback((_) => widget.onReview(imported));
          return const SizedBox(height: 120, child: Center(child: Icon(Icons.check_circle_outline, size: 48)));
        },
      );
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
