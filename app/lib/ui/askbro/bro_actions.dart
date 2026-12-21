import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../askbro/ask_query.dart';
import '../../askbro/bro_ai.dart';
import '../../data/db/plan_queries.dart';
import '../../data/recipe.dart';
import '../../import/auto_translate.dart';
import '../../plan/meal_plan.dart';
import '../../plan/plan_dates.dart';
import '../../plan/plan_providers.dart';
import '../../providers.dart';
import '../editor/recipe_editor_screen.dart';
import '../plan/plan_dialogs.dart';

/// "Cook now": straight into cook mode.
void cookNow(BuildContext context, String recipeId) => context.push('/recipe/$recipeId/cook');

MealSlot slotFor(Meal? meal) => switch (meal) {
  Meal.breakfast => MealSlot.breakfast,
  Meal.lunch => MealSlot.lunch,
  Meal.snack => MealSlot.snack,
  _ => MealSlot.dinner,
};

/// "Add to plan": day + slot (+ servings) picker, then a snackbar.
Future<void> addToPlan(BuildContext context, WidgetRef ref, Recipe r, {Meal? meal, int? people}) async {
  final base = r.servings;
  final hasBase = base != null && base > 0;
  final t = await showPlanTargetDialog(
    context,
    title: 'Add to plan',
    initialDay: ref.read(todayProvider),
    initialSlot: slotFor(meal),
    askServings: true,
    recipeServings: base,
    initialServings: hasBase ? (people?.toDouble() ?? base) : 1,
  );
  if (t == null || !context.mounted) return;
  await ref.read(databaseProvider).addPlanEntry(day: dayKey(t.day), slot: t.slot, recipeId: r.id, servings: t.servings);
  if (!context.mounted) return;
  final router = GoRouter.maybeOf(context);
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text('Added to ${t.slot.label.toLowerCase()} on ${dayLabel(t.day)}'),
      action: router == null ? null : SnackBarAction(label: 'Plan', onPressed: () => router.go('/plan')),
    ),
  );
}

/// Adds what's missing to the grocery list (skipping anything already on it).
Future<int> addMissingToGroceries(WidgetRef ref, List<String> names) =>
    ref.read(databaseProvider).addMissingGroceryItems(names);

Future<void> showBroFailure(BuildContext context, String title, String message, String detail) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(title),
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

void showNeedsKey(BuildContext context) => ScaffoldMessenger.of(context).showSnackBar(
  SnackBar(
    content: const Text("Bro's ideas need AI. Add a free API key in Settings."),
    action: SnackBarAction(label: 'Settings', onPressed: () => context.push('/settings')),
  ),
);

/// Writes the full recipe for [idea] (with a progress dialog and Cancel), opens it in the review
/// editor and returns it once the user saves, or null. The first save keeps the "not tested"
/// banner. If "Auto-translate new imports" is on, the saved recipe is translated too.
Future<Recipe?> generateAndReview(
  BuildContext context,
  WidgetRef ref,
  AskQuery q,
  BroIdea idea, {
  List<String> staples = const [],
}) async {
  final cancel = CancelToken();
  final stage = ValueNotifier<String>('Bro is writing "${idea.title}"…');
  final navigator = Navigator.of(context, rootNavigator: true);
  var open = true;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    useRootNavigator: true,
    builder: (c) => PopScope(
      canPop: false,
      child: AlertDialog(
        key: const Key('bro-writing'),
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Expanded(
              child: ValueListenableBuilder(valueListenable: stage, builder: (_, s, _) => Text(s)),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              cancel.cancel();
              open = false;
              Navigator.pop(c);
            },
            child: const Text('Cancel'),
          ),
        ],
      ),
    ),
  ).whenComplete(() => open = false);
  final outcome = await ref
      .read(broAiProvider)
      .recipe(q, idea, staples: staples, cancelToken: cancel, onStage: (s) => stage.value = s);
  if (open) navigator.pop();
  stage.dispose();
  if (cancel.isCancelled || !context.mounted) return null;
  switch (outcome) {
    case BroNeedsKey():
      showNeedsKey(context);
      return null;
    case BroFailed(:final message, :final detail):
      await showBroFailure(context, "Bro couldn't write that one", message, detail);
      return null;
    case BroOk(:final value):
      final saved = await navigator.push<Recipe>(
        MaterialPageRoute(
          builder: (_) => RecipeEditorScreen(
            recipe: value.recipe,
            isNew: true,
            markReviewed: false,
            warnings: value.warnings,
            onSaved: (c, r) => Navigator.of(c).pop(r),
          ),
        ),
      );
      if (saved != null) _autoTranslate(ref, saved);
      return saved;
  }
}

/// "Auto-translate new imports" applies to Bro's saved recipes too. Best effort, in the background.
void _autoTranslate(WidgetRef ref, Recipe saved) {
  final settings = ref.read(aiSettingsStoreProvider);
  final db = ref.read(databaseProvider);
  final run = autoTranslateWith(ref.read(recipeTranslatorProvider), settings.loadAutoTranslateLanguage);
  run(saved, CancelToken(), (_) {}).then((out) async {
    if (out?.translation case final t?) await db.saveTranslation(saved.id, t);
  }, onError: (_) {});
}
