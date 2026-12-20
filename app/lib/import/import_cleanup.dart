import 'import_inbox.dart';

/// Which entries "Clear all" removes, besides running, waiting, saved and failed ones.
enum ClearDrafts { keep, discard }

/// The Imports screen's clear actions. They only touch the inbox (and each entry's kept clips
/// and notification): saved recipes live in the DB and are never deleted here.
class ImportsCleaner {
  ImportsCleaner({
    required this.inbox,
    required this.cancel,
    required this.cancelAll,
    required this.discardClips,
    required this.clearNotification,
  });

  final ImportInbox inbox;
  final Future<void> Function(String id) cancel;

  /// Cancels every running and waiting import; the service stops once its queue is empty.
  final Future<void> Function() cancelAll;

  /// Deletes the downloads kept for a retry of this import.
  final Future<void> Function(String id) discardClips;
  final Future<void> Function(String id) clearNotification;

  /// Saved and failed imports (not drafts waiting for review, not running ones).
  static bool isFinished(InboxEntry e) =>
      (e.ok && e.savedRecipeId != null) || e.status == ImportStatus.failed;

  /// Removes one entry: cancels it first if it is running or waiting.
  Future<void> remove(InboxEntry e) async {
    if (e.active) await cancel(e.id);
    await _drop(e.id);
  }

  /// "Clear finished": saved + failed. Returns how many went.
  Future<int> clearFinished() async {
    final gone = (await inbox.list()).where(isFinished).toList();
    for (final e in gone) {
      await _drop(e.id);
    }
    return gone.length;
  }

  /// "Cancel all running/queued". Returns how many were active.
  Future<int> cancelActive() async {
    final active = (await inbox.list()).where((e) => e.active).toList();
    if (active.isEmpty) return 0;
    await cancelAll();
    for (final e in active) {
      await _drop(e.id); // the worker removes them too; this also covers a stopped worker
    }
    return active.length;
  }

  /// "Clear all": cancel + clear finished, and unreviewed drafts only with [drafts] discard.
  Future<int> clearAll({ClearDrafts drafts = ClearDrafts.keep}) async {
    var n = await cancelActive();
    n += await clearFinished();
    if (drafts == ClearDrafts.discard) {
      for (final e in (await inbox.list()).where((e) => e.awaitingReview)) {
        await _drop(e.id);
        n++;
      }
    }
    return n;
  }

  Future<void> _drop(String id) async {
    await inbox.remove(id);
    await discardClips(id).catchError((Object _) {});
    await clearNotification(id).catchError((Object _) {});
  }
}
