import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../cook/cook_view.dart';
import '../data/recipe.dart';
import '../data/db/plan_queries.dart';
import '../data/recipe_actions.dart';
import '../data/translation.dart';
import '../import/llm/translate.dart';
import '../plan/plan_dates.dart';
import '../plan/plan_providers.dart';
import '../providers.dart';
import '../theme/brand.dart';
import 'cook/scale_controls.dart';
import 'cook/timer_bar.dart';
import 'format.dart';
import 'plan/plan_dialogs.dart';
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
      data: (r) => r == null || r.deletedAt != null
          ? Scaffold(
              appBar: AppBar(),
              body: const Center(child: Text('This recipe is no longer on this device.')),
            )
          : _RecipeView(recipe: r),
    );
  }
}

enum _Action { plan, translate, duplicate, delete }

class _RecipeView extends ConsumerStatefulWidget {
  const _RecipeView({required this.recipe});
  final Recipe recipe;

  @override
  ConsumerState<_RecipeView> createState() => _RecipeViewState();
}

class _RecipeViewState extends ConsumerState<_RecipeView> {
  /// The language shown: null for the original. Starts on the auto-translate language, if
  /// this recipe has a translation in it.
  String? _lang;
  bool _langPicked = false;

  Recipe get recipe => widget.recipe;

  Future<void> _translate() async {
    final current = languageFor(recipe.language)?.code;
    final lang = await showDialog<TranslationLanguage>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Translate to'),
        children: [
          for (final l in translationLanguages)
            if (l.code != current) SimpleDialogOption(onPressed: () => Navigator.pop(context, l), child: Text(l.label)),
        ],
      ),
    );
    if (lang == null || !mounted) return;
    final outcome = await showDialog<TranslateOutcome>(
      context: context,
      barrierDismissible: false,
      builder: (_) => TranslateProgressDialog(recipe: recipe, language: lang),
    );
    if (!mounted || outcome == null) return;
    switch (outcome) {
      case Translated(:final translation):
        await ref.read(databaseProvider).saveTranslation(recipe.id, translation);
        setState(() {
          _lang = translation.lang;
          _langPicked = true;
        });
      case TranslateNeedsKey():
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Translating needs AI. Add a free API key in Settings.'),
            action: SnackBarAction(label: 'Settings', onPressed: () => context.push('/settings')),
          ),
        );
      case TranslateFailed(:final message, :final detail):
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text("Couldn't translate"),
            content: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(message),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text('Details'),
                    children: [SelectableText(detail, style: Theme.of(context).textTheme.bodySmall)],
                  ),
                ],
              ),
            ),
            actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
          ),
        );
    }
  }

  /// Day + slot + servings (starting from the servings shown on the page).
  Future<void> _addToPlan(BuildContext context, WidgetRef ref) async {
    final base = recipe.servings;
    final factor = ref.read(recipeScaleProvider(recipe.id));
    final hasBase = base != null && base > 0;
    final t = await showPlanTargetDialog(
      context,
      title: 'Add to plan',
      initialDay: ref.read(todayProvider),
      askServings: true,
      recipeServings: base,
      initialServings: hasBase ? base * factor : factor,
    );
    if (t == null || !context.mounted) return;
    await ref
        .read(databaseProvider)
        .addPlanEntry(day: dayKey(t.day), slot: t.slot, recipeId: recipe.id, servings: t.servings);
    if (!context.mounted) return;
    final router = GoRouter.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Added to ${t.slot.label.toLowerCase()} on ${dayLabel(t.day)}'),
        action: SnackBarAction(label: 'Plan', onPressed: () => router.go('/plan')),
      ),
    );
  }

  Future<void> _duplicate(BuildContext context, WidgetRef ref) async {
    final copy = await duplicateRecipe(ref.read(databaseProvider), ref.read(imageStoreProvider), recipe);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Duplicated')));
    context.pushReplacement('/recipe/${copy.id}');
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete this recipe?'),
        content: Text('"${recipe.title}" will be removed from this device.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final db = ref.read(databaseProvider);
    final messenger = ScaffoldMessenger.of(context);
    await db.setDeleted(recipe.id, DateTime.now().toUtc());
    if (!context.mounted) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
    messenger.showSnackBar(
      SnackBar(
        content: Text('Deleted "${recipe.title}"'),
        action: SnackBarAction(label: 'Undo', onPressed: () => db.setDeleted(recipe.id, null)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final translations = ref.watch(translationsProvider(recipe.id)).value ?? const <RecipeTranslation>[];
    if (!_langPicked) {
      final auto = ref.read(aiSettingsStoreProvider).autoTranslateLanguage;
      _lang = translations.any((t) => t.lang == auto) ? auto : null;
    }
    final shown = translations.where((t) => t.lang == _lang).firstOrNull;
    final factor = ref.watch(recipeScaleProvider(recipe.id));
    final r = presentRecipe(shown?.applyTo(recipe) ?? recipe, factor: factor, units: ref.watch(unitSystemProvider));
    final meta = [
      if (r.servings case final s?) 'Serves ${formatQuantity(s * factor)}',
      if (r.totalMin ?? _sum(r.prepMin, r.cookMin) case final t?) '$t min',
    ];
    return Scaffold(
      bottomNavigationBar: TimerBar(recipeId: recipe.id),
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            pinned: true,
            expandedHeight: 260,
            actions: [
              IconButton(
                icon: const Icon(Icons.edit_outlined),
                tooltip: 'Edit',
                onPressed: () => context.push('/recipe/${r.id}/edit'),
              ),
              PopupMenuButton<_Action>(
                onSelected: (a) => switch (a) {
                  _Action.plan => _addToPlan(context, ref),
                  _Action.translate => _translate(),
                  _Action.duplicate => _duplicate(context, ref),
                  _Action.delete => _delete(context, ref),
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: _Action.plan, child: Text('Add to plan')),
                  PopupMenuItem(value: _Action.translate, child: Text('Translate')),
                  PopupMenuItem(value: _Action.duplicate, child: Text('Duplicate')),
                  PopupMenuItem(value: _Action.delete, child: Text('Delete')),
                ],
              ),
            ],
            flexibleSpace: FlexibleSpaceBar(
              background: Hero(
                tag: 'recipe-image-${r.id}',
                child: RecipeImage(url: r.imageUrl, imagePath: r.imagePath, iconSize: 64),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 48),
            sliver: SliverList.list(
              children: [
                if (r.needsCheck) ...[_CheckImportBanner(method: r.extractionMethod!), const SizedBox(height: 16)],
                if (translations.isNotEmpty) ...[
                  LanguageToggle(
                    original: languageFor(recipe.language)?.name,
                    languages: [for (final t in translations) t.lang],
                    selected: _lang,
                    onSelected: (lang) => setState(() {
                      _lang = lang;
                      _langPicked = true;
                    }),
                  ),
                  if (shown != null && shown.isStaleFor(recipe))
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'The recipe changed after this translation was made.',
                              style: theme.textTheme.bodyMedium,
                            ),
                          ),
                          TextButton(onPressed: _translate, child: const Text('Translate again')),
                        ],
                      ),
                    ),
                  const SizedBox(height: 16),
                ],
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
                if (r.ingredientGroups.isNotEmpty || r.steps.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: () =>
                        context.push(Uri(path: '/recipe/${r.id}/cook', queryParameters: {'lang': ?_lang}).toString()),
                    icon: const Icon(Icons.soup_kitchen_outlined),
                    label: const Text('Start cooking'),
                  ),
                ],
                if (r.ingredientGroups.isNotEmpty) ...[
                  const SizedBox(height: 28),
                  Text('Ingredients', style: theme.textTheme.titleLarge),
                  const SizedBox(height: 8),
                  ScaleControls(recipe: recipe),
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

/// "Original / Hindi / …": which language the recipe page shows.
class LanguageToggle extends StatelessWidget {
  const LanguageToggle({
    super.key,
    required this.original,
    required this.languages,
    required this.selected,
    required this.onSelected,
  });

  /// The original's language name, if known.
  final String? original;
  final List<String> languages;
  final String? selected;
  final void Function(String? lang) onSelected;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: SegmentedButton<String>(
      showSelectedIcon: false,
      segments: [
        ButtonSegment(value: '', label: Text(original == null ? 'Original' : 'Original ($original)')),
        for (final l in languages) ButtonSegment(value: l, label: Text(languageFor(l)?.name ?? l)),
      ],
      selected: {selected ?? ''},
      onSelectionChanged: (v) => onSelected(v.first.isEmpty ? null : v.first),
    ),
  );
}

/// Runs one translation, with its stage and Cancel. Pops the [TranslateOutcome], or null when
/// cancelled.
class TranslateProgressDialog extends ConsumerStatefulWidget {
  const TranslateProgressDialog({super.key, required this.recipe, required this.language});
  final Recipe recipe;
  final TranslationLanguage language;

  @override
  ConsumerState<TranslateProgressDialog> createState() => _TranslateProgressDialogState();
}

class _TranslateProgressDialogState extends ConsumerState<TranslateProgressDialog> {
  final _cancel = CancelToken();
  String _stage = '';

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    TranslateOutcome? out;
    try {
      out = await ref
          .read(recipeTranslatorProvider)
          .translate(
            widget.recipe,
            widget.language,
            cancelToken: _cancel,
            onStage: (s) {
              if (mounted) setState(() => _stage = s);
            },
          );
    } on Object catch (e) {
      out = _cancel.isCancelled ? null : TranslateFailed("Couldn't translate this recipe.", '$e');
    }
    if (mounted && !_cancel.isCancelled) Navigator.pop(context, out);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    content: Row(
      children: [
        const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
        const SizedBox(width: 16),
        Expanded(child: Text(_stage.isEmpty ? 'Translating to ${widget.language.name}…' : '$_stage…')),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () {
          _cancel.cancel();
          Navigator.pop(context);
        },
        child: const Text('Cancel'),
      ),
    ],
  );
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
