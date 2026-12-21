import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../../backup/backup_format.dart';
import '../../cookbooks/cookbook_providers.dart';
import '../../cookbooks/smart.dart';
import '../../cookbooks/sort_filter.dart';
import '../../data/cookbook.dart';
import '../../data/recipe.dart';
import '../../providers.dart';
import '../recipes_list_screen.dart';
import 'cookbook_widgets.dart';
import 'recipe_filter_bar.dart';

/// `/cookbook/<id>`: one cookbook (or a smart one, `smart:<name>`) with search, sort and filters.
class CookbookDetailScreen extends ConsumerStatefulWidget {
  const CookbookDetailScreen({super.key, required this.cookbookId});
  final String cookbookId;

  @override
  ConsumerState<CookbookDetailScreen> createState() => _CookbookDetailScreenState();
}

class _CookbookDetailScreenState extends ConsumerState<CookbookDetailScreen> {
  late final SmartCookbook? _smart = SmartCookbook.fromId(widget.cookbookId);
  String _query = '';
  RecipeFilter _filter = const RecipeFilter();
  RecipeSort _sort = RecipeSort.recent;

  void _say(String text, {SnackBarAction? action}) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), action: action));

  @override
  Widget build(BuildContext context) {
    final smart = _smart;
    final CookbookInfo? book;
    final AsyncValue<List<RecipeSummary>> recipes;
    if (smart != null) {
      book = null;
      recipes = ref.watch(smartRecipesProvider(smart));
    } else {
      final books = ref.watch(cookbooksProvider);
      book = books.value?.where((b) => b.id == widget.cookbookId).firstOrNull;
      if (books.hasValue && book == null) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('This cookbook is gone.')),
        );
      }
      recipes = ref.watch(cookbookRecipesProvider(widget.cookbookId));
    }
    final title = smart?.label ?? book?.name ?? '';
    final emoji = smart?.emoji ?? book?.emoji;
    final kcalOf = ref.watch(kcalLookupProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(emoji == null ? title : '$emoji  $title', maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (smart != null)
            PopupMenuButton<String>(
              onSelected: (_) async {
                await ref.read(hiddenSmartProvider.notifier).setHidden(smart, true);
                if (!context.mounted) return;
                context.pop();
                _say('“${smart.label}” is hidden. Show it again from All cookbooks.');
              },
              itemBuilder: (_) => const [PopupMenuItem(value: 'hide', child: Text('Hide this cookbook'))],
            )
          else if (book != null)
            _BookMenu(book: book, onSay: _say),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(64),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: SearchBar(
              hintText: 'Search this cookbook',
              leading: const Icon(Icons.search),
              elevation: const WidgetStatePropertyAll(0),
              onChanged: (q) => setState(() => _query = q.trim().toLowerCase()),
            ),
          ),
        ),
      ),
      body: recipes.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text("Couldn't load recipes: $e")),
        data: (all) {
          if (all.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  smart?.description ??
                      'No recipes here yet. Add one from its page (“Add to cookbook”), or long-press '
                          'recipes on Home to add several.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
              ),
            );
          }
          final searched = _query.isEmpty
              ? all
              : [
                  for (final r in all)
                    if (r.title.toLowerCase().contains(_query) ||
                        r.ingredientNames.any((i) => i.toLowerCase().contains(_query)))
                      r,
                ];
          final list = sortAndFilter(searched, filter: _filter, sort: _sort, kcalOf: kcalOf);
          return ListView.builder(
            padding: const EdgeInsets.only(bottom: 32),
            itemCount: list.length + 1,
            itemBuilder: (context, i) {
              if (i == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    RecipeFilterBar(
                      recipes: all,
                      filter: _filter,
                      onChanged: (f) => setState(() => _filter = f),
                      sort: _sort,
                      onSort: (s) => setState(() => _sort = s),
                    ),
                    if (list.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(32),
                        child: Text('No recipes match.', textAlign: TextAlign.center),
                      ),
                  ],
                );
              }
              final r = list[i - 1];
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                child: RecipeCard(
                  recipe: r,
                  onLongPress: switch (book) {
                    final b? => () => _removeSheet(b, r),
                    null => null,
                  },
                ),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _removeSheet(CookbookInfo book, RecipeSummary r) async {
    final remove = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: ListTile(
          leading: const Icon(Icons.remove_circle_outline),
          title: Text('Remove from “${book.name}”'),
          subtitle: const Text('The recipe stays in your collection.'),
          onTap: () => Navigator.pop(c, true),
        ),
      ),
    );
    if (remove != true) return;
    final db = ref.read(databaseProvider);
    final at = r.addedAt;
    await db.removeFromCookbook(book.id, [r.id]);
    if (!mounted) return;
    _say(
      'Removed “${r.title}”.',
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () => db.addToCookbooks([r.id], [book.id], now: at),
      ),
    );
  }
}

/// A user cookbook's menu: rename and icon, cover, share, delete.
class _BookMenu extends ConsumerWidget {
  const _BookMenu({required this.book, required this.onSay});
  final CookbookInfo book;
  final void Function(String text, {SnackBarAction? action}) onSay;

  @override
  Widget build(BuildContext context, WidgetRef ref) => PopupMenuButton<String>(
    onSelected: (v) => switch (v) {
      'edit' => _edit(context, ref),
      'cover' => _pickCover(ref),
      'autoCover' => ref.read(databaseProvider).updateCookbook(book.id, coverPath: const Value(null)),
      'share' => _share(context, ref),
      'delete' => _delete(context, ref),
      _ => null,
    },
    itemBuilder: (_) => [
      const PopupMenuItem(value: 'edit', child: Text('Rename or change icon')),
      const PopupMenuItem(value: 'cover', child: Text('Choose cover photo')),
      if (book.coverPath != null) const PopupMenuItem(value: 'autoCover', child: Text('Use first recipe as cover')),
      const PopupMenuItem(value: 'share', child: Text('Share cookbook')),
      const PopupMenuItem(value: 'delete', child: Text('Delete cookbook')),
    ],
  );

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final r = await showCookbookDialog(
      context,
      name: book.name,
      emoji: book.emoji,
      title: 'Edit cookbook',
      action: 'Save',
    );
    if (r == null) return;
    await ref.read(databaseProvider).updateCookbook(book.id, name: r.name, emoji: Value(r.emoji));
  }

  /// The photo is copied into app storage (backed up and shared with the cookbook). The old
  /// picked cover is cleaned up on the next app start.
  Future<void> _pickCover(WidgetRef ref) async {
    final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1600, imageQuality: 85);
    if (x == null) return;
    final name = await ref.read(imageStoreProvider).add(x.path, prefix: coverPrefix);
    await ref.read(databaseProvider).updateCookbook(book.id, coverPath: Value(name));
  }

  Future<void> _share(BuildContext context, WidgetRef ref) async {
    final service = ref.read(backupServiceProvider);
    if (service == null) return;
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/cookbook_share');
      if (await dir.exists()) await dir.delete(recursive: true); // earlier shares are done by now
      await dir.create(recursive: true);
      final name = cookbookFileName(book.name);
      final file = File('${dir.path}/$name');
      await service.exportCookbook(book.id, file);
      await ref.read(filesBridgeProvider).share(file.path, name);
    } on Object catch (e) {
      onSay("Couldn't share the cookbook: ${e.runtimeType}.");
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete “${book.name}”?'),
        content: const Text('Only the cookbook is deleted. Its recipes stay in your collection.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final db = ref.read(databaseProvider);
    final messenger = ScaffoldMessenger.of(context);
    context.pop();
    final gone = await db.deleteCookbook(book.id);
    if (gone == null) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text('Deleted “${book.name}”.'),
        action: SnackBarAction(label: 'Undo', onPressed: () => db.restoreCookbook(gone.$1, gone.$2)),
      ),
    );
  }
}

/// "SousBro-cookbook-Weeknight-dinners.sousbro".
String cookbookFileName(String name) {
  final slug = name.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
  return 'SousBro-cookbook-${slug.isEmpty ? 'shared' : (slug.length > 40 ? slug.substring(0, 40) : slug)}'
      '$backupExtension';
}
