import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../import/import_inbox.dart';
import '../import/import_panel.dart';
import '../import/import_service.dart';
import '../providers.dart';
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
  const ImportResultScreen({super.key, required this.importId});
  final String importId;

  @override
  ConsumerState<ImportResultScreen> createState() => _ImportResultScreenState();
}

class _ImportResultScreenState extends ConsumerState<ImportResultScreen> {
  late final Future<InboxEntry?> _entry = _load();

  Future<InboxEntry?> _load() async {
    unawaited(ref.read(backgroundImportProvider).clearResult(widget.importId));
    final e = await ref.read(importInboxProvider).get(widget.importId);
    if (e != null && e.ok && e.savedRecipeId != null) {
      // Saved by the share flow: nothing left in the inbox, open the editor on the saved recipe.
      await _remove();
      if (mounted) context.pushReplacement('/recipe/${e.savedRecipeId}/edit');
    }
    return e;
  }

  Future<void> _remove() => ref.read(importInboxProvider).remove(widget.importId);

  void _home() => context.canPop() ? context.pop() : context.go('/');

  Future<void> _retry(InboxEntry e) async {
    await _remove();
    final id = const Uuid().v4();
    final bg = ref.read(backgroundImportProvider);
    await bg.enqueue(id, e.url);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text("Importing again… you'll get a notification when it's done.")),
    );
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
            unawaited(_remove());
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
            onClose: () {
              unawaited(_remove());
              _home();
            },
            onRetry: isRetryable(kind) ? () => _retry(e) : null,
            needsAiKey: kind == ImportFailure.needsAiKey || kind == ImportFailure.videoNeedsGemini,
            onOpenSettings: () => context.push('/settings'),
          ),
        ),
      );
    },
  );
}
