import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/db/plan_queries.dart';
import '../../grocery/aisles.dart';
import '../../grocery/grocery_list.dart';
import '../../plan/plan_providers.dart';
import '../../providers.dart';
import '../plan/plan_screen.dart' show confirm;
import '../share_text.dart' as share;
import '../ingredient_icon.dart';
import 'grocery_actions.dart';

enum _Menu { clearTicked, clearAll, pantry }

/// One grocery list, by aisle. Tick, add, move to another aisle, share.
class GroceryScreen extends ConsumerWidget {
  const GroceryScreen({super.key});

  Future<void> _menu(BuildContext context, WidgetRef ref, _Menu m) async {
    final db = ref.read(databaseProvider);
    switch (m) {
      case _Menu.clearTicked:
        await db.clearCheckedGrocery();
      case _Menu.clearAll:
        final ok = await confirm(
          context,
          title: 'Clear the whole list?',
          body: 'Every item goes, including the ones you added.',
          action: 'Clear list',
        );
        if (ok == true) await db.clearGrocery();
      case _Menu.pantry:
        await showPantryDialog(context, ref);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(groceryProvider);
    final list = items.value ?? const <GroceryItem>[];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Groceries'),
        actions: [
          IconButton(
            key: const Key('what-can-i-cook'),
            tooltip: 'What can I cook?',
            icon: const Icon(Icons.soup_kitchen_outlined),
            onPressed: () => context.go('/ask/cook'),
          ),
          IconButton(
            tooltip: 'Share list',
            icon: const Icon(Icons.share_outlined),
            onPressed: list.isEmpty ? null : () => share.shareText(shareText(list), subject: 'Grocery list'),
          ),
          PopupMenuButton<_Menu>(
            onSelected: (m) => _menu(context, ref, m),
            itemBuilder: (_) => [
              PopupMenuItem(
                value: _Menu.clearTicked,
                enabled: list.any((i) => i.checked),
                child: const Text('Clear ticked'),
              ),
              PopupMenuItem(value: _Menu.clearAll, enabled: list.isNotEmpty, child: const Text('Clear list')),
              const PopupMenuItem(value: _Menu.pantry, child: Text('Pantry staples')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => showGenerateSheet(context, ref),
        icon: const Icon(Icons.auto_awesome_motion_outlined),
        label: const Text('Make list'),
      ),
      body: items.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text("Couldn't load the list: $e")),
        data: (list) => ListView(
          padding: const EdgeInsets.only(bottom: 96),
          children: [
            const _AddItemField(),
            if (list.isEmpty)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'Your list is empty. Make one from your meal plan or from recipes, or add items yourself.',
                  textAlign: TextAlign.center,
                ),
              ),
            for (final aisle in Aisle.values)
              if (list.where((i) => i.aisle == aisle).toList() case final inAisle when inAisle.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: Text(aisle.label, style: Theme.of(context).textTheme.titleSmall),
                ),
                for (final i in inAisle) _ItemTile(item: i),
              ],
          ],
        ),
      ),
    );
  }
}

class _AddItemField extends ConsumerStatefulWidget {
  const _AddItemField();

  @override
  ConsumerState<_AddItemField> createState() => _AddItemFieldState();
}

class _AddItemFieldState extends ConsumerState<_AddItemField> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    _controller.clear();
    await ref.read(databaseProvider).addManualGroceryItem(text);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
    child: TextField(
      key: const Key('add-grocery-item'),
      controller: _controller,
      textCapitalization: TextCapitalization.sentences,
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(
        hintText: 'Add an item',
        prefixIcon: const Icon(Icons.add),
        suffixIcon: IconButton(tooltip: 'Add', icon: const Icon(Icons.keyboard_return), onPressed: _add),
      ),
      onSubmitted: (_) => _add(),
    ),
  );
}

class _ItemTile extends ConsumerStatefulWidget {
  const _ItemTile({required this.item});
  final GroceryItem item;

  @override
  ConsumerState<_ItemTile> createState() => _ItemTileState();
}

class _ItemTileState extends ConsumerState<_ItemTile> {
  bool _open = false;

  Future<void> _options() async {
    final item = widget.item;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(item.name, style: Theme.of(c).textTheme.titleMedium)),
            if (ref.read(showEmojisProvider))
              ListTile(
                leading: const Icon(Icons.emoji_emotions_outlined),
                title: const Text('Change emoji'),
                onTap: () => Navigator.pop(c, 'emoji'),
              ),
            ListTile(
              leading: const Icon(Icons.swap_horiz),
              title: const Text('Move to another aisle'),
              onTap: () => Navigator.pop(c, 'aisle'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Remove'),
              onTap: () => Navigator.pop(c, 'remove'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    final db = ref.read(databaseProvider);
    if (choice == 'remove') return db.deleteGroceryItem(item.id);
    if (choice == 'emoji') return editIngredientEmoji(context, ref, item.name);
    final aisle = await showDialog<Aisle>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text('Move "${item.name}" to'),
        children: [
          RadioGroup<Aisle>(
            groupValue: item.aisle,
            onChanged: (v) => Navigator.pop(c, v),
            child: Column(
              children: [for (final a in Aisle.values) RadioListTile<Aisle>(value: a, title: Text(a.label))],
            ),
          ),
        ],
      ),
    );
    if (aisle != null && aisle != item.aisle) await db.moveGroceryItem(item, aisle);
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final theme = Theme.of(context);
    final done = item.checked;
    final style = done
        ? TextStyle(decoration: TextDecoration.lineThrough, color: theme.colorScheme.onSurfaceVariant)
        : null;
    final sources = item.sources;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          leading: Checkbox(
            value: done,
            onChanged: (v) => ref.read(databaseProvider).setGroceryChecked(item.id, v ?? false),
          ),
          title: ref.watch(showEmojisProvider)
              ? Row(
                  children: [
                    Opacity(
                      opacity: done ? 0.4 : 1,
                      child: IngredientIconView(name: item.name, size: 20),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(item.name, style: style)),
                  ],
                )
              : Text(item.name, style: style),
          subtitle: item.amount == null && sources.isEmpty
              ? null
              : Text(
                  [
                    ?item.amount,
                    if (sources.isNotEmpty) sources.length == 1 ? sources.single.title : '${sources.length} recipes',
                  ].join(' · '),
                  style: style,
                ),
          trailing: sources.isEmpty
              ? null
              : Icon(_open ? Icons.expand_less : Icons.expand_more, semanticLabel: 'Show recipes'),
          onTap: sources.isEmpty ? () => _options() : () => setState(() => _open = !_open),
          onLongPress: _options,
        ),
        if (_open)
          Padding(
            padding: const EdgeInsets.fromLTRB(72, 0, 16, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final s in sources)
                  ActionChip(label: Text(s.title), onPressed: () => context.push('/recipe/${s.recipeId}')),
              ],
            ),
          ),
      ],
    );
  }
}

/// Edit the pantry staples (one per line). Reset brings back salt, water, sugar, oil.
Future<void> showPantryDialog(BuildContext context, WidgetRef ref) async {
  final store = ref.read(pantryStoreProvider);
  final controller = TextEditingController(text: store.staples.join('\n'));
  final result = await showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Pantry staples'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text("Left out of generated lists, since you always have them. One per line."),
          const SizedBox(height: 12),
          TextField(
            key: const Key('pantry-field'),
            controller: controller,
            maxLines: 8,
            minLines: 4,
            decoration: const InputDecoration(border: OutlineInputBorder()),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, 'reset'), child: const Text('Reset')),
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, 'save'), child: const Text('Save')),
      ],
    ),
  );
  if (result == 'reset') await store.reset();
  if (result == 'save') await store.set(controller.text.split('\n'));
  controller.dispose();
}
