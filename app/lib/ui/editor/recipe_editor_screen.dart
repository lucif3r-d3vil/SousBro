import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../cookbooks/smart.dart';
import '../../data/recipe.dart';
import '../../providers.dart';
import '../askbro/ai_banner.dart';
import '../cookbooks/cookbook_widgets.dart';
import '../recipe_image.dart';
import 'recipe_draft.dart';

/// One editor for both flows: reviewing a fresh import ([isNew]: not in the DB yet) and editing
/// a saved recipe. Nothing is written until Save; Discard writes nothing.
class RecipeEditorScreen extends ConsumerStatefulWidget {
  const RecipeEditorScreen({
    super.key,
    required this.recipe,
    required this.isNew,
    this.onSaved,
    this.onDiscard,
    this.markReviewed = true,
    this.warnings = const [],
    this.openSaveTo = false,
  });

  final Recipe recipe;
  final bool isNew;

  /// Called after the recipe is saved. Defaults to popping the screen.
  final void Function(BuildContext context, Recipe saved)? onSaved;

  /// Called when the user discards. Defaults to popping the screen.
  final void Function(BuildContext context)? onDiscard;

  /// False for Ask Bro's first save: an AI-created recipe stays "not tested" until the user
  /// edits and saves it later.
  final bool markReviewed;

  /// Diet or avoid-list breaks to show on an AI-created recipe.
  final List<String> warnings;

  /// Open the "Save to…" cookbook picker right away (the share notification's action).
  final bool openSaveTo;

  @override
  ConsumerState<RecipeEditorScreen> createState() => _RecipeEditorScreenState();
}

class _RecipeEditorScreenState extends ConsumerState<RecipeEditorScreen> {
  late final RecipeDraft _draft = RecipeDraft.fromRecipe(widget.recipe);

  /// Photos picked in this session: deleted again if they don't end up saved.
  final _picked = <String>{};
  final _tagController = TextEditingController();
  bool _dirty = false;
  bool _saving = false;

  /// The cookbooks it goes in. A new recipe's are written on Save; a saved recipe's (the share
  /// flow, editing) right when picked, so they stick even if the edit is discarded.
  Set<String> _cookbooks = {};

  @override
  void initState() {
    super.initState();
    if (!widget.isNew) {
      ref.read(databaseProvider).cookbookIdsFor(widget.recipe.id).then((ids) {
        if (mounted) setState(() => _cookbooks = ids);
        if (widget.openSaveTo && mounted) _pickCookbooks();
      });
    } else if (widget.openSaveTo) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _pickCookbooks());
    }
  }

  Future<void> _pickCookbooks() async {
    final picked = await showCookbookPicker(context, selected: _cookbooks);
    if (picked == null || !mounted) return;
    setState(() => _cookbooks = picked);
    if (!widget.isNew) await ref.read(databaseProvider).setRecipeCookbooks(widget.recipe.id, picked);
  }

  Widget _cookbooksRow(ThemeData theme) {
    final n = _cookbooks.length;
    final summary = n == 0
        ? SmartCookbook.recent.label
        : '${SmartCookbook.recent.label} + ${n == 1 ? '1 cookbook' : '$n cookbooks'}';
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        key: const Key('editor-save-to'),
        leading: const Icon(Icons.collections_bookmark_outlined),
        title: const Text('Save to…'),
        subtitle: Text(summary),
        trailing: const Icon(Icons.chevron_right),
        onTap: _pickCookbooks,
      ),
    );
  }

  @override
  void dispose() {
    _tagController.dispose();
    super.dispose();
  }

  void _change(VoidCallback fn) => setState(() {
    fn();
    _dirty = true;
  });

  Future<void> _pickImage() async {
    final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 2048, imageQuality: 88);
    if (x == null) return;
    final name = await ref.read(imageStoreProvider).add(x.path);
    if (!mounted) return;
    _picked.add(name);
    _change(() => _draft.imagePath = name);
  }

  Future<void> _save() async {
    if (_draft.title.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Give the recipe a title.')));
      return;
    }
    setState(() => _saving = true);
    final images = ref.read(imageStoreProvider);
    final draft = _draft.toRecipe(DateTime.now().toUtc());
    final saved = widget.markReviewed ? draft : draft.copyWith(editedAt: null);
    try {
      final db = ref.read(databaseProvider);
      await db.saveRecipe(saved);
      if (widget.isNew && _cookbooks.isNotEmpty) await db.setRecipeCookbooks(saved.id, _cookbooks);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Couldn't save: $e")));
      return;
    }
    // Drop photos that were picked and then replaced, and the old photo if it was replaced.
    for (final name in _picked) {
      if (name != saved.imagePath) await images.delete(name);
    }
    if (widget.recipe.imagePath != saved.imagePath) await images.delete(widget.recipe.imagePath);
    if (!mounted) return;
    // Refresh readers (detail screen) only after leaving: the edit route watches this provider too.
    final container = ProviderScope.containerOf(context, listen: false);
    (widget.onSaved ?? (c, _) => Navigator.of(c).pop())(context, saved);
    container.invalidate(recipeProvider(saved.id));
  }

  Future<void> _discard() async {
    if (_dirty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(widget.isNew ? 'Discard this import?' : 'Discard your changes?'),
          content: Text(
            widget.isNew ? "The recipe won't be saved." : 'The saved recipe stays as it was before you edited it.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep editing')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Discard')),
          ],
        ),
      );
      if (ok != true) return;
    }
    final images = ref.read(imageStoreProvider);
    for (final name in _picked) {
      await images.delete(name);
    }
    if (!mounted) return;
    (widget.onDiscard ?? (c) => Navigator.of(c).pop())(context);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final d = _draft;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving) _discard();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(icon: const Icon(Icons.close), tooltip: 'Discard', onPressed: _saving ? null : _discard),
          title: Text(
            widget.isNew ? (widget.recipe.isAiGenerated ? 'Review Bro\'s recipe' : 'Review import') : 'Edit recipe',
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(onPressed: _saving ? null : _discard, child: const Text('Discard')),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    key: const Key('editor-save'),
                    onPressed: _saving ? null : _save,
                    child: const Text('Save'),
                  ),
                ),
              ],
            ),
          ),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            if (widget.recipe.needsCheck) ...[
              if (widget.recipe.isAiGenerated) AiCreatedBanner(warnings: widget.warnings) else const _AiCheckBanner(),
              const SizedBox(height: 16),
            ],
            _imageSection(theme),
            const SizedBox(height: 16),
            _cookbooksRow(theme),
            const SizedBox(height: 16),
            TextFormField(
              key: const Key('editor-title'),
              initialValue: d.title,
              decoration: const InputDecoration(labelText: 'Title'),
              textCapitalization: TextCapitalization.sentences,
              onChanged: (v) => _change(() => d.title = v),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                _numberField('Serves', d.servings, (v) => d.servings = v, decimal: true),
                const SizedBox(width: 8),
                _numberField('Prep min', d.prepMin, (v) => d.prepMin = v),
                const SizedBox(width: 8),
                _numberField('Cook min', d.cookMin, (v) => d.cookMin = v),
                const SizedBox(width: 8),
                _numberField('Total min', d.totalMin, (v) => d.totalMin = v),
              ],
            ),
            const SizedBox(height: 24),
            _sectionHeader(theme, 'Ingredients', 'Add group', () => _change(() => d.groups.add(DraftGroup()))),
            Text(
              'Edit each line as you would write it, e.g. "2-3 cloves garlic, minced".',
              style: theme.textTheme.bodySmall,
            ),
            ReorderableListView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              onReorderItem: (a, b) => _change(() => reorder(d.groups, a, b)),
              children: [for (final (gi, g) in d.groups.indexed) _groupEditor(ObjectKey(g), gi, g, theme)],
            ),
            if (d.groups.isEmpty)
              TextButton.icon(
                onPressed: () => _change(() => d.groups.add(DraftGroup(lines: [DraftLine('')]))),
                icon: const Icon(Icons.add),
                label: const Text('Add ingredient'),
              ),
            const SizedBox(height: 24),
            _sectionHeader(theme, 'Steps', 'Add step', () => _change(() => d.steps.add(DraftStep('')))),
            ReorderableListView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              onReorderItem: (a, b) => _change(() => reorder(d.steps, a, b)),
              children: [
                for (final (si, s) in d.steps.indexed)
                  Padding(
                    key: ObjectKey(s),
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ReorderableDragStartListener(
                          index: si,
                          child: const Padding(padding: EdgeInsets.all(12), child: Icon(Icons.drag_handle)),
                        ),
                        Expanded(
                          child: TextFormField(
                            initialValue: s.text,
                            minLines: 1,
                            maxLines: 6,
                            decoration: InputDecoration(labelText: 'Step ${si + 1}'),
                            textCapitalization: TextCapitalization.sentences,
                            onChanged: (v) => _change(() => s.text = v),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline),
                          tooltip: 'Delete step',
                          onPressed: () => _change(() => d.steps.remove(s)),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 24),
            Text('Tags', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final t in d.tags) InputChip(label: Text(t), onDeleted: () => _change(() => d.tags.remove(t))),
              ],
            ),
            TextField(
              controller: _tagController,
              decoration: const InputDecoration(labelText: 'Add a tag', suffixIcon: Icon(Icons.add)),
              textInputAction: TextInputAction.done,
              onSubmitted: (v) {
                final t = v.trim();
                if (t.isNotEmpty && !d.tags.contains(t)) _change(() => d.tags.add(t));
                _tagController.clear();
              },
            ),
            const SizedBox(height: 24),
            Text('Notes', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            TextFormField(
              initialValue: d.notes,
              minLines: 3,
              maxLines: 10,
              decoration: const InputDecoration(hintText: 'Your tweaks, substitutions, what worked'),
              textCapitalization: TextCapitalization.sentences,
              onChanged: (v) => _change(() => d.notes = v),
            ),
          ],
        ),
      ),
    );
  }

  Widget _imageSection(ThemeData theme) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: RecipeImage(url: _draft.base.imageUrl, imagePath: _draft.imagePath, iconSize: 48),
        ),
      ),
      Row(
        children: [
          TextButton.icon(
            onPressed: _pickImage,
            icon: const Icon(Icons.photo_library_outlined),
            label: const Text('Replace photo'),
          ),
          if (_draft.imagePath != null)
            TextButton(
              onPressed: () => _change(() => _draft.imagePath = null),
              child: Text(_draft.base.imageUrl == null ? 'Remove photo' : 'Use source photo'),
            ),
        ],
      ),
    ],
  );

  Widget _numberField(String label, String initial, void Function(String) set, {bool decimal = false}) => Expanded(
    child: TextFormField(
      initialValue: initial,
      decoration: InputDecoration(labelText: label),
      keyboardType: TextInputType.numberWithOptions(decimal: decimal),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(decimal ? r'[0-9.,]' : r'[0-9]'))],
      onChanged: (v) => _change(() => set(v)),
    ),
  );

  Widget _sectionHeader(ThemeData theme, String title, String addLabel, VoidCallback onAdd) => Row(
    children: [
      Expanded(child: Text(title, style: theme.textTheme.titleLarge)),
      TextButton.icon(onPressed: onAdd, icon: const Icon(Icons.add), label: Text(addLabel)),
    ],
  );

  Widget _groupEditor(Key key, int index, DraftGroup g, ThemeData theme) => Padding(
    key: key,
    padding: const EdgeInsets.only(top: 12),
    child: Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
        child: Column(
          children: [
            Row(
              children: [
                ReorderableDragStartListener(
                  index: index,
                  child: const Padding(padding: EdgeInsets.all(12), child: Icon(Icons.drag_indicator)),
                ),
                Expanded(
                  child: TextFormField(
                    initialValue: g.name,
                    decoration: const InputDecoration(hintText: 'Group name (optional), e.g. Marinade'),
                    onChanged: (v) => _change(() => g.name = v),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline),
                  tooltip: 'Delete group',
                  onPressed: () => _change(() => _draft.groups.remove(g)),
                ),
              ],
            ),
            ReorderableListView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              onReorderItem: (a, b) => _change(() => reorder(g.lines, a, b)),
              children: [
                for (final (li, l) in g.lines.indexed)
                  Row(
                    key: ObjectKey(l),
                    children: [
                      ReorderableDragStartListener(
                        index: li,
                        child: const Padding(padding: EdgeInsets.all(12), child: Icon(Icons.drag_handle)),
                      ),
                      Expanded(
                        child: TextFormField(
                          initialValue: l.text,
                          decoration: const InputDecoration(isDense: true, hintText: 'e.g. 200 g paneer, cubed'),
                          onChanged: (v) => _change(() => l.text = v),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.remove_circle_outline),
                        tooltip: 'Delete ingredient',
                        onPressed: () => _change(() => g.lines.remove(l)),
                      ),
                    ],
                  ),
              ],
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _change(() => g.lines.add(DraftLine(''))),
                icon: const Icon(Icons.add),
                label: const Text('Add ingredient'),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Shown for llm/video imports that haven't been reviewed yet.
class _AiCheckBanner extends StatelessWidget {
  const _AiCheckBanner();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: theme.colorScheme.tertiaryContainer, borderRadius: BorderRadius.circular(12)),
      child: Row(
        children: [
          Icon(Icons.fact_check_outlined, color: theme.colorScheme.onTertiaryContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Check quantities, AI read this',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onTertiaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
