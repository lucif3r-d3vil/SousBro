import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../import/import_cleanup.dart';
import '../import/import_inbox.dart';
import '../import/import_service.dart';
import '../providers.dart';

/// Re-reads the inbox when the import service reports anything, and every few seconds (the
/// worker writes the status files; events only reach the app while it is open).
mixin _InboxRefresh<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  List<InboxEntry> entries = const [];
  StreamSubscription<Object?>? _events;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    refresh();
    _events = ref.read(backgroundImportProvider).events.listen((_) => refresh());
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => refresh());
  }

  Future<void> refresh() async {
    final list = await ref.read(importInboxProvider).list();
    if (mounted) setState(() => entries = list);
  }

  @override
  void dispose() {
    _events?.cancel();
    _timer?.cancel();
    super.dispose();
  }
}

/// Imports that need a look: running, waiting, failed, or waiting for review.
int importsBadgeCount(List<InboxEntry> entries) =>
    entries.where((e) => e.active || e.status == ImportStatus.failed || e.awaitingReview).length;

/// The home screen's "Imports" button, with a count badge.
class ImportsButton extends ConsumerStatefulWidget {
  const ImportsButton({super.key});

  @override
  ConsumerState<ImportsButton> createState() => _ImportsButtonState();
}

class _ImportsButtonState extends ConsumerState<ImportsButton> with _InboxRefresh {
  @override
  Widget build(BuildContext context) {
    final n = importsBadgeCount(entries);
    return IconButton(
      tooltip: 'Imports',
      onPressed: () async {
        await context.push('/imports');
        refresh();
      },
      icon: Badge(isLabelVisible: n > 0, label: Text('$n'), child: const Icon(Icons.downloading)),
    );
  }
}

/// Every queued, running, retrying, failed and recently finished import, with its actions.
class ImportsScreen extends ConsumerStatefulWidget {
  const ImportsScreen({super.key});

  @override
  ConsumerState<ImportsScreen> createState() => _ImportsScreenState();
}

class _ImportsScreenState extends ConsumerState<ImportsScreen> with _InboxRefresh {
  Future<void> _retry(InboxEntry e) async {
    await ref.read(backgroundImportProvider).enqueue(e.id, e.url, source: e.source.name);
    await refresh();
  }

  Future<void> _cancel(InboxEntry e) async {
    await ref.read(backgroundImportProvider).cancel(e.id);
    await refresh();
  }

  /// Removes one entry. A draft waiting for review is only discarded after a confirm.
  Future<bool> _dismiss(InboxEntry e) async {
    if (e.awaitingReview && !await _confirmDiscardDraft()) return false;
    await ref.read(importsCleanerProvider).remove(e);
    await refresh();
    return true;
  }

  Future<bool> _confirmDiscardDraft() async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Discard this draft?'),
          content: const Text("This recipe hasn't been reviewed or saved yet. It will be gone."),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep')),
            TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Discard')),
          ],
        ),
      ) ??
      false;

  Future<void> _clear(String action) async {
    final cleaner = ref.read(importsCleanerProvider);
    final int n;
    switch (action) {
      case 'finished':
        n = await cleaner.clearFinished();
      case 'cancel':
        n = await cleaner.cancelActive();
      default:
        final drafts = await showDialog<ClearDrafts>(context: context, builder: (_) => const ClearAllDialog());
        if (drafts == null) return;
        n = await cleaner.clearAll(drafts: drafts);
    }
    await refresh();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(n == 0 ? 'Nothing to clear' : '$n ${n == 1 ? 'import' : 'imports'} cleared')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Imports'),
      actions: [
        PopupMenuButton<String>(
          tooltip: 'Clear',
          icon: const Icon(Icons.clear_all),
          onSelected: _clear,
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'finished', child: Text('Clear finished')),
            PopupMenuItem(value: 'cancel', child: Text('Cancel all running/queued')),
            PopupMenuItem(value: 'all', child: Text('Clear all')),
          ],
        ),
      ],
    ),
    body: entries.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text(
                'No imports right now. Share a recipe link to SousBro, or paste one with +.',
                style: Theme.of(context).textTheme.bodyLarge,
                textAlign: TextAlign.center,
              ),
            ),
          )
        : RefreshIndicator(
            onRefresh: refresh,
            child: ListView.separated(
              itemCount: entries.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final e = entries[i];
                return Dismissible(
                  key: ValueKey('import-${e.id}'),
                  background: const _RemoveBackground(Alignment.centerLeft),
                  secondaryBackground: const _RemoveBackground(Alignment.centerRight),
                  confirmDismiss: (_) => _dismiss(e),
                  child: ImportTile(
                    entry: e,
                    onCancel: _cancel,
                    onRetry: _retry,
                    onDismiss: _dismiss,
                    onOpen: (e) => context.push(
                      e.savedRecipeId != null && e.recipe == null ? '/recipe/${e.savedRecipeId}' : '/import/${e.id}',
                    ),
                  ),
                );
              },
            ),
          ),
  );
}

class _RemoveBackground extends StatelessWidget {
  const _RemoveBackground(this.alignment);
  final Alignment alignment;

  @override
  Widget build(BuildContext context) => Container(
    color: Theme.of(context).colorScheme.errorContainer,
    alignment: alignment,
    padding: const EdgeInsets.symmetric(horizontal: 24),
    child: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.onErrorContainer),
  );
}

/// "Clear all": cancels running imports and clears finished ones. Saved recipes always stay;
/// unreviewed drafts go only when the box is ticked. Pops a [ClearDrafts], or null.
class ClearAllDialog extends StatefulWidget {
  const ClearAllDialog({super.key});

  @override
  State<ClearAllDialog> createState() => _ClearAllDialogState();
}

class _ClearAllDialogState extends State<ClearAllDialog> {
  bool _drafts = false;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Clear all imports?'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Running and waiting imports are cancelled, and the list is cleared. Saved recipes are kept.'),
        const SizedBox(height: 8),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _drafts,
          onChanged: (v) => setState(() => _drafts = v ?? false),
          title: const Text('Also discard unreviewed drafts'),
        ),
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      TextButton(
        onPressed: () => Navigator.pop(context, _drafts ? ClearDrafts.discard : ClearDrafts.keep),
        child: const Text('Clear all'),
      ),
    ],
  );
}

/// One import on the Imports screen.
class ImportTile extends StatelessWidget {
  const ImportTile({
    super.key,
    required this.entry,
    required this.onCancel,
    required this.onRetry,
    required this.onDismiss,
    required this.onOpen,
  });

  final InboxEntry entry;
  final void Function(InboxEntry) onCancel;
  final void Function(InboxEntry) onRetry;
  final void Function(InboxEntry) onDismiss;
  final void Function(InboxEntry) onOpen;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final theme = Theme.of(context);
    final source = e.source == ImportSource.share ? 'Shared' : 'Pasted';
    final (icon, status) = switch (e.status) {
      ImportStatus.queued => (const Icon(Icons.hourglass_empty), 'Waiting'),
      ImportStatus.running when e.retrying => (Icon(Icons.autorenew, color: theme.colorScheme.tertiary), 'Retrying'),
      ImportStatus.running => (
        const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
        'Importing',
      ),
      ImportStatus.failed => (Icon(Icons.error_outline, color: theme.colorScheme.error), 'Failed'),
      ImportStatus.done when e.awaitingReview => (const Icon(Icons.rate_review_outlined), 'Ready to review'),
      ImportStatus.done => (const Icon(Icons.check_circle_outline), 'Saved'),
    };
    final line = switch (e.status) {
      ImportStatus.queued || ImportStatus.running => e.stage ?? '',
      ImportStatus.failed => e.message ?? '',
      ImportStatus.done => e.message ?? e.title ?? '', // e.g. auto-translate didn't work
    };
    return ListTile(
      leading: icon,
      title: Text(
        e.status == ImportStatus.done && e.title != null ? e.title! : e.host,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text('$source · $status${line.isEmpty ? '' : '\n$line'}', maxLines: 3, overflow: TextOverflow.ellipsis),
      isThreeLine: line.isNotEmpty,
      onTap: e.active ? null : () => onOpen(e),
      onLongPress: () => _confirmRemove(context),
      trailing: switch (e.status) {
        ImportStatus.queued ||
        ImportStatus.running => TextButton(onPressed: () => onCancel(e), child: const Text('Cancel')),
        ImportStatus.failed => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextButton(onPressed: () => onRetry(e), child: const Text('Retry')),
            PopupMenuButton<String>(
              onSelected: (v) => v == 'details' ? onOpen(e) : onDismiss(e),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'details', child: Text('View details')),
                PopupMenuItem(value: 'dismiss', child: Text('Dismiss')),
              ],
            ),
          ],
        ),
        ImportStatus.done => TextButton(
          onPressed: () => onOpen(e),
          child: Text(e.awaitingReview ? 'Review' : 'Open recipe'),
        ),
      },
    );
  }

  /// Long-press: "Remove from list" (cancels a running import first), and the Details of a
  /// finished import that has a note (auto-translate failed).
  Future<void> _confirmRemove(BuildContext context) async {
    final showDetails = entry.ok && entry.detail != null;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showDetails)
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: const Text('View details'),
                onTap: () => Navigator.pop(context, 'details'),
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(entry.active ? 'Cancel and remove from list' : 'Remove from list'),
              subtitle: entry.ok && entry.savedRecipeId != null ? const Text('The saved recipe stays.') : null,
              onTap: () => Navigator.pop(context, 'remove'),
            ),
          ],
        ),
      ),
    );
    if (action == 'remove') onDismiss(entry);
    if (action == 'details' && context.mounted) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(entry.message ?? 'Details'),
          content: SingleChildScrollView(child: SelectableText(entry.detail!)),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
        ),
      );
    }
  }
}
