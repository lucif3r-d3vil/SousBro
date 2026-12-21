import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../data/recipe.dart';
import '../../data/translation.dart';
import '../auto_translate.dart';
import '../import_inbox.dart';
import '../import_service.dart';

/// One import may take at most this long, retries and fallbacks included (the wake lock is 15 min).
const importTimeLimit = Duration(minutes: 12);

/// Clips of failed imports are kept this long, so Retry doesn't download them again.
const retainedClipTtl = Duration(hours: 1);

/// One link to import, from the share sheet or the app's paste flow. [id] names its inbox entry;
/// a retry uses the same id (and so the clip kept from the failed try).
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

  /// A waiting job was cancelled before it started (no [begin], so no wake lock to release).
  void dropped(ImportJob job);

  /// Nothing left to do: the service can stop.
  void idle();
}

/// Writes "About this dish" for a just-imported recipe, or returns null (off, or it failed).
typedef AutoIntro = Future<RecipeIntro?> Function(
  Recipe recipe,
  CancelToken cancelToken,
  void Function(String stage) onStage,
);

/// Runs imports one at a time, first in first out, each capped at [timeLimit]. Every import's
/// status (queued, running, retrying, done, failed) is kept in the [inbox] for the Imports screen;
/// shared imports are saved right away ([saveRecipe]), pasted ones wait there as drafts.
class ImportQueue {
  ImportQueue({
    required this.service,
    required this.inbox,
    required this.saveRecipe,
    required this.host,
    this.timeLimit = importTimeLimit,
    this.purgeClips,
    this.autoTranslate,
    this.saveTranslation,
    this.autoIntro,
  });

  final ImportService service;
  final ImportInbox inbox;
  final Future<void> Function(Recipe recipe) saveRecipe;
  final QueueHost host;
  final Duration timeLimit;

  /// Deletes kept clips older than [retainedClipTtl] (the video bridge), after every import.
  final Future<void> Function()? purgeClips;

  /// "Auto-translate new imports" (null: off). Runs after a successful import; its failure
  /// never fails the import.
  final AutoTranslate? autoTranslate;

  /// Stores a shared import's translation next to the saved recipe.
  final Future<void> Function(String recipeId, RecipeTranslation translation)? saveTranslation;

  /// "Auto-write intros for new imports" (returns null when off). Runs after a successful
  /// import; its failure never fails the import (the recipe just has no intro).
  final AutoIntro? autoIntro;

  CancelToken? _translateToken;

  final _waiting = Queue<ImportJob>();
  ImportJob? _current;
  ImportRun? _run;
  bool _draining = false;
  bool _timedOut = false;

  /// Status writes, in order (so a late "running" never overwrites the result).
  Future<void> _writes = Future.value();

  /// Completes when every status write queued so far is on disk.
  @visibleForTesting
  Future<void> get pendingWrites => _writes;

  ImportJob? get current => _current;
  List<ImportJob> get waiting => List.unmodifiable(_waiting);

  /// Adds a job (ignored if its id is already queued or running).
  void enqueue(ImportJob job) {
    if (_current?.id == job.id || _waiting.any((j) => j.id == job.id)) return;
    _waiting.add(job);
    _status(job, ImportStatus.queued, 'Waiting…');
    if (!_draining) unawaited(_drain());
  }

  /// Cancels the job with [id] (the running one when null). Returns whether one was found.
  bool cancel([String? id]) {
    final current = _current;
    if (current != null && (id == null || id == current.id)) {
      _run?.cancel();
      _translateToken?.cancel();
      return true;
    }
    final gone = _waiting.where((j) => j.id == id).toList();
    _waiting.removeWhere((j) => j.id == id);
    for (final j in gone) {
      _write(() => inbox.remove(j.id));
      host.dropped(j);
    }
    return gone.isNotEmpty;
  }

  /// Cancels the running job and drops every waiting one (the service then stops, see
  /// [QueueHost.idle]). Returns how many jobs were stopped.
  int cancelAll() {
    final gone = _waiting.toList();
    _waiting.clear();
    for (final j in gone) {
      _write(() => inbox.remove(j.id));
      host.dropped(j);
    }
    final running = _current != null;
    if (running) {
      _run?.cancel();
      _translateToken?.cancel();
    }
    return gone.length + (running ? 1 : 0);
  }

  void _write(Future<void> Function() w) {
    _writes = _writes.then((_) => w()).catchError((Object _) {}); // the list is best effort
  }

  void _status(ImportJob job, ImportStatus status, String stage) => _write(() async {
    final now = DateTime.now().toUtc();
    final old = await inbox.get(job.id);
    await inbox.put(
      InboxEntry(
        id: job.id,
        source: job.source,
        url: job.url,
        createdAt: old?.createdAt ?? now,
        updatedAt: now,
        status: status,
        stage: stage,
      ),
    );
  });

  /// Writes the final entry after every pending status write.
  Future<void> _final(Future<void> Function() w) {
    _write(w);
    return _writes;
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
          final failed = _failed(job, ImportFailure.failed, "The import didn't finish. Please try again.", '$e');
          entry = failed;
          await _final(() => inbox.put(failed));
        } finally {
          _current = null;
          _run = null;
          if (entry == null) await _final(() => inbox.remove(job.id));
          host.end(job, entry); // releases the wake lock, whatever happened
          await purgeClips?.call().catchError((Object _) {});
        }
      }
    } finally {
      _draining = false;
      host.idle();
    }
  }

  InboxEntry _failed(
    ImportJob job,
    ImportFailure kind,
    String message,
    String? detail, {
    bool ocrDataMissing = false,
  }) => InboxEntry(
    id: job.id,
    source: job.source,
    url: job.url,
    createdAt: DateTime.now().toUtc(),
    failure: kind,
    message: message,
    detail: detail,
    ocrDataMissing: ocrDataMissing,
  );

  /// Auto-translate after a successful import. Cancel or the time cap skip it (the recipe is
  /// kept); any error becomes a note, never a failed import.
  Future<AutoTranslation?> _translate(Recipe recipe, void Function(String) stage) async {
    final token = _translateToken = CancelToken();
    try {
      return await autoTranslate!(recipe, token, stage);
    } on Object catch (e) {
      if (token.isCancelled) return const AutoTranslation(message: 'Translation was cancelled.');
      return AutoTranslation(message: "Couldn't translate this recipe.", detail: '$e');
    } finally {
      _translateToken = null;
    }
  }

  /// Auto-intro after a successful import (shares the translation's cancel token). Any error
  /// means no intro, never a failed import.
  Future<RecipeIntro?> _intro(Recipe recipe, void Function(String) stage) async {
    final token = _translateToken = CancelToken();
    try {
      return await autoIntro!(recipe, token, stage);
    } on Object {
      return null;
    } finally {
      _translateToken = null;
    }
  }

  Future<InboxEntry?> _runOne(ImportJob job) async {
    _status(job, ImportStatus.running, 'Starting…');
    final run = service.start(job.url, source: job.source, importId: job.id);
    _run = run;
    _timedOut = false;
    final timer = Timer(timeLimit, () {
      _timedOut = true;
      run.cancel();
      _translateToken?.cancel();
    });
    void stage(String stage) {
      if (stage.isEmpty) return;
      final text = '${stage[0].toUpperCase()}${stage.substring(1)}…';
      host.progress(job, text, _waiting.length);
      _status(job, ImportStatus.running, text);
    }

    var last = run.current;
    AutoTranslation? auto;
    try {
      await for (final s in run.states) {
        last = s;
        if (s case ImportInProgress(stage: final st?)) stage(st);
      }
      if (last case ImportSucceeded(:final recipe) when autoTranslate != null) {
        auto = await _translate(recipe, stage);
      }
      if (last case ImportSucceeded(:final recipe) when autoIntro != null && !_timedOut) {
        if (await _intro(recipe, stage) case final intro?) last = ImportSucceeded(recipe.copyWith(intro: intro));
      }
    } finally {
      timer.cancel();
    }
    final now = DateTime.now().toUtc();
    InboxEntry entry;
    switch (last) {
      case ImportSucceeded(:final recipe) when job.source == ImportSource.share:
        try {
          await saveRecipe(recipe); // the share sheet's quick flow: saved now, reviewed later
          var (message, detail) = (auto?.message, auto?.detail);
          if (auto?.translation case final t? when saveTranslation != null) {
            try {
              await saveTranslation!(recipe.id, t);
            } on Object catch (e) {
              (message, detail) = ("The translation couldn't be saved on this device.", '$e');
            }
          }
          entry = InboxEntry(
            id: job.id,
            source: job.source,
            url: job.url,
            createdAt: now,
            savedRecipeId: recipe.id,
            title: recipe.title,
            message: message,
            detail: detail,
          );
        } on Object catch (e) {
          entry = _failed(
            job,
            ImportFailure.failed,
            "The recipe was imported but couldn't be saved on this device.",
            '$e',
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
          translation: auto?.translation,
          message: auto?.message,
          detail: auto?.detail,
        );
      case ImportFailed(:final kind, :final message, :final detail, :final ocrDataMissing):
        entry = _failed(job, kind, message, detail, ocrDataMissing: ocrDataMissing);
      case ImportCancelled() when _timedOut:
        entry = _failed(
          job,
          ImportFailure.failed,
          'The import took longer than ${timeLimit.inMinutes} minutes and was stopped. Tap Retry to try again.',
          run.log.compose('Stopped after ${timeLimit.inMinutes} minutes (retries and fallbacks included).'),
        );
      default:
        return null; // cancelled
    }
    await _final(() => inbox.put(entry));
    return entry;
  }
}
