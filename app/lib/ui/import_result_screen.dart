import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../import/import_inbox.dart';
import '../import/import_panel.dart';
import '../import/import_service.dart';
import '../import/ocr/tessdata.dart';
import '../nutrition/nutrition_providers.dart';
import '../providers.dart';
import 'settings_ocr.dart';
import 'editor/recipe_editor_screen.dart';

/// `/import/<id>`: the result of a background import, from its notification or the paste flow.
///
/// - shared + ok: already saved, so this opens its editor (the "check this import" banner stays
///   until the user saves a review).
/// - pasted + ok: the review editor on the unsaved draft; only Save stores it.
/// - failed: the error with Details, plus Retry (and Settings when a key is missing).
///
/// The inbox entry is removed once the user is done with it.
class ImportResultScreen extends ConsumerStatefulWidget {
  const ImportResultScreen({super.key, required this.importId, this.openSaveTo = false});
  final String importId;

  /// From the "Save to…" notification action: open the cookbook picker in the editor.
  final bool openSaveTo;

  @override
  ConsumerState<ImportResultScreen> createState() => _ImportResultScreenState();
}

class _ImportResultScreenState extends ConsumerState<ImportResultScreen> {
  late final Future<InboxEntry?> _entry = _load();

  Future<InboxEntry?> _load() async {
    unawaited(ref.read(backgroundImportProvider).clearResult(widget.importId));
    final e = await ref.read(importInboxProvider).get(widget.importId);
    if (e != null && e.ok && e.savedRecipeId != null) {
      // Saved (share flow): it stays on the Imports screen for a day; open the editor on the recipe.
      if (mounted) context.pushReplacement('/recipe/${e.savedRecipeId}/edit${widget.openSaveTo ? '?saveTo=1' : ''}');
      unawaited(_matchNutrition(e.savedRecipeId!));
    }
    return e;
  }

  /// Right after an import: let the AI match this recipe's unknown ingredients (once).
  Future<void> _matchNutrition(String id) async {
    final r = await ref.read(databaseProvider).getRecipe(id);
    if (r != null) await ref.read(aiMatchRunnerProvider).run(r);
  }

  Future<void> _remove() => ref.read(importInboxProvider).remove(widget.importId);

  void _home() => context.canPop() ? context.pop() : context.go('/');

  /// Retries under the same id, so a clip kept from the failed try isn't downloaded again.
  Future<void> _retry(InboxEntry e) async {
    await ref.read(backgroundImportProvider).enqueue(e.id, e.url, source: e.source.name);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text("Importing again… you'll get a notification when it's done.")));
    _home();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<InboxEntry?>(
    future: _entry,
    builder: (context, snap) {
      final e = snap.data;
      if (snap.connectionState != ConnectionState.done || (e != null && e.savedRecipeId != null && e.ok)) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      if (e == null) {
        return Scaffold(
          appBar: AppBar(title: const Text('Import')),
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'This import is no longer here. It may have been reviewed already, or it was older than '
              '${inboxTtl.inDays} days.',
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ),
        );
      }
      if (e.recipe case final recipe? when e.ok) {
        return RecipeEditorScreen(
          recipe: recipe,
          isNew: true,
          onSaved: (context, saved) {
            // Auto-translate's result is stored with the recipe (stale if review changed it).
            if (e.translation case final t?) unawaited(ref.read(databaseProvider).saveTranslation(saved.id, t));
            // Listed as saved on the Imports screen for a day.
            unawaited(ref.read(importInboxProvider).put(e.copyWith(savedRecipeId: saved.id, clearRecipe: true)));
            unawaited(ref.read(aiMatchRunnerProvider).run(saved));
            context.pushReplacement('/recipe/${saved.id}');
          },
          onDiscard: (context) {
            unawaited(_remove());
            _home();
          },
        );
      }
      final kind = e.failure ?? ImportFailure.failed;
      return Scaffold(
        appBar: AppBar(title: const Text('Import failed')),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ImportFailureView(
            message: e.message ?? "The import didn't finish.",
            detail: e.detail,
            onClose: _home, // stays on the Imports screen (Retry, Dismiss) for up to ${inboxTtl.inDays} days
            onRetry: isRetryable(kind) || e.ocrDataMissing ? () => _retry(e) : null,
            extra: e.ocrDataMissing ? _OcrOffer(onReady: () => _retry(e)) : null,
            needsAiKey: kind == ImportFailure.needsAiKey || kind == ImportFailure.videoNeedsGemini,
            onOpenSettings: () => context.push('/settings'),
          ),
        ),
      );
    },
  );
}

/// "No AI could read the video": offer the on-screen text reader (exact size), then retry.
class _OcrOffer extends ConsumerWidget {
  const _OcrOffer({required this.onReady});
  final VoidCallback onReady;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final store = ref.watch(tessdataStoreProvider);
    if (store == null) return const SizedBox.shrink();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'SousBro can read the on-screen text on your phone instead. It needs a one-time download of '
              '${TessdataSet.fast.sizeLabel}.',
            ),
            const SizedBox(height: 8),
            FilledButton.tonal(
              onPressed: () async {
                if (await confirmAndDownloadTessdata(context, store, TessdataSet.fast)) onReady();
              },
              child: Text('Download text reader (${TessdataSet.fast.sizeLabel})'),
            ),
          ],
        ),
      ),
    );
  }
}
