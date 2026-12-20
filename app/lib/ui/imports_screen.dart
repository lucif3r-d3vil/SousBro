import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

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

  Future<void> _dismiss(InboxEntry e) async {
    await ref.read(importInboxProvider).remove(e.id);
    await refresh();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Imports')),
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
              itemBuilder: (context, i) => ImportTile(
                entry: entries[i],
                onCancel: _cancel,
                onRetry: _retry,
                onDismiss: _dismiss,
                onOpen: (e) => context.push(
                  e.savedRecipeId != null && e.recipe == null ? '/recipe/${e.savedRecipeId}' : '/import/${e.id}',
                ),
              ),
            ),
          ),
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
      ImportStatus.done => e.title ?? '',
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
}
