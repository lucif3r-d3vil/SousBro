import 'dart:async';
import 'dart:collection';

import '../../data/recipe.dart';
import '../import_inbox.dart';
import '../import_service.dart';

/// One link to import, from the share sheet or the app's paste flow. [id] names its inbox entry.
class ImportJob {
  const ImportJob({required this.id, required this.url, required this.source});
  final String id;
  final String url;
  final ImportSource source;
}

/// What the queue tells the platform side (the foreground service): notification text, the
/// wake lock and when to stop. [end] always follows [begin], also when the import throws.
abstract interface class QueueHost {
  /// A job starts: hold the wake lock, show "Importing recipe…".
  void begin(ImportJob job, int waiting);
  void progress(ImportJob job, String stage, int waiting);

  /// A job is over: release the wake lock. [entry] is null when it was cancelled.
  void end(ImportJob job, InboxEntry? entry);

  /// Nothing left to do: the service can stop.
  void idle();
}

/// Runs imports one at a time, first in first out. Every result goes into the [inbox]; shared
/// imports are saved right away ([saveRecipe]), pasted ones wait there as drafts for review.
class ImportQueue {
  ImportQueue({required this.service, required this.inbox, required this.saveRecipe, required this.host});

  final ImportService service;
  final ImportInbox inbox;
  final Future<void> Function(Recipe recipe) saveRecipe;
  final QueueHost host;

  final _waiting = Queue<ImportJob>();
  ImportJob? _current;
  ImportRun? _run;
  bool _draining = false;

  ImportJob? get current => _current;
  List<ImportJob> get waiting => List.unmodifiable(_waiting);

  /// Adds a job (ignored if its id is already queued or running).
  void enqueue(ImportJob job) {
    if (_current?.id == job.id || _waiting.any((j) => j.id == job.id)) return;
    _waiting.add(job);
    if (!_draining) unawaited(_drain());
  }

  /// Cancels the job with [id] (the running one when null). Returns whether one was found.
  bool cancel([String? id]) {
    final current = _current;
    if (current != null && (id == null || id == current.id)) {
      _run?.cancel();
      return true;
    }
    final before = _waiting.length;
    _waiting.removeWhere((j) => j.id == id);
    return _waiting.length != before;
  }

  Future<void> _drain() async {
    _draining = true;
    try {
      while (_waiting.isNotEmpty) {
        final job = _waiting.removeFirst();
        _current = job;
        InboxEntry? entry;
        host.begin(job, _waiting.length);
        try {
          entry = await _runOne(job);
        } on Object catch (e) {
          entry = InboxEntry(
            id: job.id,
            source: job.source,
            url: job.url,
            createdAt: DateTime.now().toUtc(),
            failure: ImportFailure.failed,
            message: "The import didn't finish. Please try again.",
            detail: '$e',
          );
          await inbox.put(entry).catchError((Object _) {});
        } finally {
          _current = null;
          _run = null;
          host.end(job, entry); // releases the wake lock, whatever happened
        }
      }
    } finally {
      _draining = false;
      host.idle();
    }
  }

  Future<InboxEntry?> _runOne(ImportJob job) async {
    final run = service.start(job.url, source: job.source);
    _run = run;
    var last = run.current;
    await for (final s in run.states) {
      last = s;
      if (s case ImportInProgress(stage: final stage?) when stage.isNotEmpty) {
        host.progress(job, '${stage[0].toUpperCase()}${stage.substring(1)}…', _waiting.length);
      }
    }
    final now = DateTime.now().toUtc();
    InboxEntry entry;
    switch (last) {
      case ImportSucceeded(:final recipe) when job.source == ImportSource.share:
        try {
          await saveRecipe(recipe); // the share sheet's quick flow: saved now, reviewed later
          entry = InboxEntry(id: job.id, source: job.source, url: job.url, createdAt: now, savedRecipeId: recipe.id, title: recipe.title);
        } on Object catch (e) {
          entry = InboxEntry(
            id: job.id,
            source: job.source,
            url: job.url,
            createdAt: now,
            failure: ImportFailure.failed,
            message: "The recipe was imported but couldn't be saved on this device.",
            detail: '$e',
          );
        }
      case ImportSucceeded(:final recipe):
        entry = InboxEntry(
          id: job.id,
          source: job.source,
          url: job.url,
          createdAt: now,
          recipe: recipe,
          title: recipe.title,
        );
      case ImportFailed(:final kind, :final message, :final detail):
        entry = InboxEntry(
          id: job.id,
          source: job.source,
          url: job.url,
          createdAt: now,
          failure: kind,
          message: message,
          detail: detail,
        );
      default:
        return null; // cancelled
    }
    await inbox.put(entry);
    return entry;
  }
}
