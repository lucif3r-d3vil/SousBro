import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../cookbooks/cookbook_providers.dart';
import '../../cookbooks/smart.dart';
import '../../data/cookbook.dart';
import '../../providers.dart';
import '../recipe_image.dart';

/// Emojis offered for a cookbook (any other one can be typed).
const cookbookEmojis = [
  '🍲', '🍛', '🥘', '🍜', '🍝', '🥗', '🍳', '🥞', '🍰', '🍪', '🥟', '🌮', //
  '🍕', '🥪', '🍱', '🍚', '🫓', '🥦', '🍗', '🐟', '☕', '🎉', '🏠', '⭐',
];

/// Asks for a cookbook's name and emoji. Null when cancelled.
Future<({String name, String? emoji})?> showCookbookDialog(
  BuildContext context, {
  String? name,
  String? emoji,
  String title = 'New cookbook',
  String action = 'Create',
}) => showDialog<({String name, String? emoji})>(
  context: context,
  builder: (_) => _CookbookDialog(name: name, emoji: emoji, title: title, action: action),
);

class _CookbookDialog extends StatefulWidget {
  const _CookbookDialog({this.name, this.emoji, required this.title, required this.action});
  final String? name;
  final String? emoji;
  final String title;
  final String action;

  @override
  State<_CookbookDialog> createState() => _CookbookDialogState();
}

class _CookbookDialogState extends State<_CookbookDialog> {
  late final _name = TextEditingController(text: widget.name);
  late String? _emoji = widget.emoji;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _done() {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    Navigator.pop(context, (name: name.length > 80 ? name.substring(0, 80) : name, emoji: _emoji));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            maxLength: 80,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Name', hintText: 'Weeknight dinners'),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _done(),
          ),
          const SizedBox(height: 8),
          Text('Icon', style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: 8),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              ChoiceChip(
                label: const Text('None'),
                selected: _emoji == null,
                onSelected: (_) => setState(() => _emoji = null),
              ),
              for (final e in {...cookbookEmojis, ?_emoji})
                ChoiceChip(
                  label: Text(e, style: const TextStyle(fontSize: 18)),
                  selected: _emoji == e,
                  onSelected: (_) => setState(() => _emoji = e),
                ),
            ],
          ),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _name.text.trim().isEmpty ? null : _done, child: Text(widget.action)),
    ],
  );
}

/// Asks for a name and emoji and creates the cookbook. Returns its id, or null when cancelled.
Future<String?> createCookbookFlow(BuildContext context, WidgetRef ref) async {
  final db = ref.read(databaseProvider);
  final r = await showCookbookDialog(context);
  if (r == null) return null;
  final id = const Uuid().v4();
  await db.createCookbook(id: id, name: r.name, emoji: r.emoji);
  return id;
}

/// "Save to…": ticks the cookbooks a recipe goes in. "Recently added" is always ticked (it's
/// automatic), so saving with nothing else ticked is fine. Null when dismissed.
Future<Set<String>?> showCookbookPicker(
  BuildContext context, {
  required Set<String> selected,
  String title = 'Save to…',
  String action = 'Done',
  bool showRecent = true,
}) => showModalBottomSheet<Set<String>>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _CookbookPicker(selected: selected, title: title, action: action, showRecent: showRecent),
);

class _CookbookPicker extends ConsumerStatefulWidget {
  const _CookbookPicker({required this.selected, required this.title, required this.action, required this.showRecent});
  final Set<String> selected;
  final String title;
  final String action;
  final bool showRecent;

  @override
  ConsumerState<_CookbookPicker> createState() => _CookbookPickerState();
}

class _CookbookPickerState extends ConsumerState<_CookbookPicker> {
  late final _selected = {...widget.selected};

  @override
  Widget build(BuildContext context) {
    final books = ref.watch(cookbooksProvider).value ?? const <CookbookInfo>[];
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(widget.title, style: theme.textTheme.titleLarge),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (widget.showRecent)
                    CheckboxListTile(
                      value: true,
                      onChanged: null,
                      secondary: Text(SmartCookbook.recent.emoji, style: const TextStyle(fontSize: 22)),
                      title: Text(SmartCookbook.recent.label),
                      subtitle: const Text('Always, automatically'),
                    ),
                  for (final b in books)
                    CheckboxListTile(
                      value: _selected.contains(b.id),
                      onChanged: (on) => setState(() => on == true ? _selected.add(b.id) : _selected.remove(b.id)),
                      secondary: Text(b.emoji ?? '📒', style: const TextStyle(fontSize: 22)),
                      title: Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(recipeCount(b.count)),
                    ),
                  ListTile(
                    leading: const Icon(Icons.add),
                    title: const Text('New cookbook'),
                    onTap: () async {
                      final id = await createCookbookFlow(context, ref);
                      if (id != null && mounted) setState(() => _selected.add(id));
                    },
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
              child: FilledButton(onPressed: () => Navigator.pop(context, {..._selected}), child: Text(widget.action)),
            ),
          ],
        ),
      ),
    );
  }
}

String recipeCount(int n) => n == 1 ? '1 recipe' : '$n recipes';

/// A cookbook's square cover: the picked photo, else its first recipe's, else its emoji.
class CookbookCover extends StatelessWidget {
  const CookbookCover({super.key, this.path, this.url, this.emoji, this.iconSize = 32});
  final String? path;
  final String? url;
  final String? emoji;
  final double iconSize;

  @override
  Widget build(BuildContext context) =>
      RecipeImage(url: url, imagePath: path, emoji: emoji ?? '📒', iconSize: iconSize);
}

/// A cookbook card for the home strip and the cookbooks grid.
class CookbookCard extends StatelessWidget {
  const CookbookCard({
    super.key,
    required this.name,
    required this.count,
    required this.onTap,
    this.emoji,
    this.path,
    this.url,
    this.smart = false,
    this.onLongPress,
  });

  final String name;
  final int count;
  final String? emoji;
  final String? path;
  final String? url;
  final bool smart;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CookbookCover(path: path, url: url, emoji: emoji),
                  if (emoji != null && (path != null || url != null))
                    Positioned(
                      left: 6,
                      top: 6,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surface.withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                          child: Text(emoji!, style: const TextStyle(fontSize: 16)),
                        ),
                      ),
                    ),
                  if (smart)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: Icon(
                        Icons.auto_awesome,
                        size: 16,
                        color: theme.colorScheme.onPrimaryContainer,
                        semanticLabel: 'Automatic',
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: theme.textTheme.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(recipeCount(count), style: theme.textTheme.bodySmall),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
