import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../cookbooks/cookbook_providers.dart';
import '../../cookbooks/smart.dart';
import '../../data/cookbook.dart';
import '../../providers.dart';
import 'cookbook_widgets.dart';
import 'cookbooks_strip.dart';

/// `/cookbooks`: every cookbook as a grid, reordering, and which smart cookbooks to show.
class CookbooksScreen extends ConsumerStatefulWidget {
  const CookbooksScreen({super.key});

  @override
  ConsumerState<CookbooksScreen> createState() => _CookbooksScreenState();
}

class _CookbooksScreenState extends ConsumerState<CookbooksScreen> {
  bool _reordering = false;

  @override
  Widget build(BuildContext context) {
    final books = ref.watch(cookbooksProvider).value ?? const <CookbookInfo>[];
    final smart = ref.watch(visibleSmartProvider);
    final hidden = ref.watch(hiddenSmartProvider);
    final theme = Theme.of(context);
    const grid = SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 180,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      childAspectRatio: 0.8,
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cookbooks'),
        actions: [
          if (books.length > 1)
            _reordering
                ? TextButton(onPressed: () => setState(() => _reordering = false), child: const Text('Done'))
                : IconButton(
                    tooltip: 'Reorder',
                    icon: const Icon(Icons.swap_vert),
                    onPressed: () => setState(() => _reordering = true),
                  ),
        ],
      ),
      floatingActionButton: _reordering
          ? null
          : FloatingActionButton.extended(
              onPressed: () async {
                final id = await createCookbookFlow(context, ref);
                if (id != null && context.mounted) context.push('/cookbook/$id');
              },
              icon: const Icon(Icons.add),
              label: const Text('New cookbook'),
            ),
      body: _reordering
          ? ReorderableListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: books.length,
              onReorderItem: (from, to) {
                final ids = [for (final b in books) b.id];
                ids.insert(to, ids.removeAt(from));
                ref.read(databaseProvider).reorderCookbooks(ids);
              },
              itemBuilder: (_, i) => ListTile(
                key: ValueKey(books[i].id),
                leading: Text(books[i].emoji ?? '📒', style: const TextStyle(fontSize: 22)),
                title: Text(books[i].name),
                subtitle: Text(recipeCount(books[i].count)),
                trailing: ReorderableDragStartListener(index: i, child: const Icon(Icons.drag_handle)),
              ),
            )
          : CustomScrollView(
              slivers: [
                _header(theme, 'Your cookbooks'),
                if (books.isEmpty)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16),
                      child: Text('Make one for weeknights, parties, Mum’s recipes… A recipe can be in several.'),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverGrid.builder(
                      gridDelegate: grid,
                      itemCount: books.length,
                      itemBuilder: (_, i) {
                        final b = books[i];
                        return CookbookCard(
                          name: b.name,
                          count: b.count,
                          emoji: b.emoji,
                          path: b.cover.path,
                          url: b.cover.url,
                          onTap: () => context.push('/cookbook/${b.id}'),
                        );
                      },
                    ),
                  ),
                _header(theme, 'Smart cookbooks'),
                if (smart.isNotEmpty)
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverGrid.builder(
                      gridDelegate: grid,
                      itemCount: smart.length,
                      itemBuilder: (_, i) => SmartCookbookCard(smart: smart[i]),
                    ),
                  ),
                SliverToBoxAdapter(
                  child: ExpansionTile(
                    title: const Text('Show or hide smart cookbooks'),
                    subtitle: const Text('Filled automatically, read-only'),
                    children: [
                      for (final s in SmartCookbook.values)
                        SwitchListTile(
                          secondary: Text(s.emoji, style: const TextStyle(fontSize: 20)),
                          title: Text(s.label),
                          subtitle: Text(s.description),
                          value: !hidden.contains(s.id),
                          onChanged: (on) => ref.read(hiddenSmartProvider.notifier).setHidden(s, !on),
                        ),
                    ],
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 96)),
              ],
            ),
    );
  }

  Widget _header(ThemeData theme, String text) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Text(text, style: theme.textTheme.titleMedium),
    ),
  );
}
