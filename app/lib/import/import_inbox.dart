import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../data/recipe.dart';
import '../data/translation.dart';
import 'import_service.dart';

/// Unreviewed drafts and failed imports wait this long.
const inboxTtl = Duration(days: 7);

/// Finished (saved) imports stay listed on the Imports screen this long.
const finishedTtl = Duration(hours: 24);

/// Where an import is.
enum ImportStatus { queued, running, done, failed }

/// One import, from queued to its result: written by the import worker, read by the app
/// (Imports screen, notifications, `/import/<id>`).
///
/// - done + [savedRecipeId]: saved (shared imports right away, pasted ones after review).
/// - done + [recipe]: a pasted import's unsaved draft; the app opens review, and only Save stores it.
/// - failed: [message] and [detail] (with the Details header and AI trace).
class InboxEntry {
  const InboxEntry({
    required this.id,
    required this.source,
    required this.url,
    required this.createdAt,
    ImportStatus? status,
    DateTime? updatedAt,
    this.stage,
    this.recipe,
    this.savedRecipeId,
    this.title,
    this.failure,
    this.message,
    this.detail,
    this.ocrDataMissing = false,
    this.translation,
  }) : status = status ?? (failure == null ? ImportStatus.done : ImportStatus.failed),
       updatedAt = updatedAt ?? createdAt;

  final String id;
  final ImportSource source;
  final String url;
  final DateTime createdAt;
  final DateTime updatedAt;
  final ImportStatus status;

  /// What a running import is doing ("Google is busy, retrying (2/3)…").
  final String? stage;
  final Recipe? recipe;
  final String? savedRecipeId;

  /// The recipe's title (for the notification and the list), when it worked.
  final String? title;
  final ImportFailure? failure;
  final String? message;
  final String? detail;

  /// OCR was skipped because its language data isn't downloaded (the app offers it).
  final bool ocrDataMissing;

  /// Auto-translate's result for a draft, saved with it from review. (Saved imports store
  /// theirs in the DB right away.) On a done entry, [message] and [detail] say why
  /// auto-translate failed, if it did.
  final RecipeTranslation? translation;

  bool get ok => status == ImportStatus.done;
  bool get active => status == ImportStatus.queued || status == ImportStatus.running;
  bool get retrying => status == ImportStatus.running && (stage?.contains('retrying') ?? false);

  /// A pasted import waiting for review.
  bool get awaitingReview => ok && recipe != null && savedRecipeId == null;

  String get host => Uri.tryParse(url)?.host.replaceFirst('www.', '') ?? url;

  InboxEntry copyWith({ImportStatus? status, String? stage, String? savedRecipeId, bool clearRecipe = false}) =>
      InboxEntry(
        id: id,
        source: source,
        url: url,
        createdAt: createdAt,
        status: status ?? this.status,
        updatedAt: DateTime.now().toUtc(),
        stage: stage ?? this.stage,
        recipe: clearRecipe ? null : recipe,
        savedRecipeId: savedRecipeId ?? this.savedRecipeId,
        title: title,
        failure: failure,
        message: message,
        detail: detail,
        ocrDataMissing: ocrDataMissing,
        translation: clearRecipe ? null : translation,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'source': source.name,
    'url': url,
    'status': status.name,
    'created_at': createdAt.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
    'stage': stage,
    'recipe': ?recipe?.toJson(),
    'extraction_method': ?recipe?.extractionMethod,
    'intro': ?recipe?.intro?.toJson(),
    'saved_recipe_id': savedRecipeId,
    'title': title,
    'failure': failure?.name,
    'message': message,
    'detail': detail,
    'ocr_data_missing': ocrDataMissing,
    'translation': ?translation?.toJson(),
  };

  factory InboxEntry.fromJson(Map<String, dynamic> j) {
    final failure = j['failure'] as String?;
    final status = j['status'] as String?;
    final created = DateTime.parse(j['created_at'] as String);
    return InboxEntry(
      id: j['id'] as String,
      source: ImportSource.values.byName(j['source'] as String),
      url: j['url'] as String,
      createdAt: created,
      updatedAt: DateTime.tryParse(j['updated_at'] as String? ?? '') ?? created,
      status: status == null
          ? null
          : ImportStatus.values.firstWhere((s) => s.name == status, orElse: () => ImportStatus.failed),
      stage: j['stage'] as String?,
      recipe: j['recipe'] == null
          ? null
          : Recipe.fromJson(
              j['recipe'] as Map<String, dynamic>,
              extractionMethod: j['extraction_method'] as String?,
            ).copyWith(intro: RecipeIntro.tryFromJson(j['intro'])),
      savedRecipeId: j['saved_recipe_id'] as String?,
      title: j['title'] as String?,
      failure: failure == null
          ? null
          : ImportFailure.values.firstWhere((f) => f.name == failure, orElse: () => ImportFailure.failed),
      message: j['message'] as String?,
      detail: j['detail'] as String?,
      ocrDataMissing: j['ocr_data_missing'] == true,
      translation: j['translation'] == null
          ? null
          : RecipeTranslation.fromJson(j['translation'] as Map<String, dynamic>),
    );
  }
}

/// Every import, one JSON file each in app storage (not the DB): written by the import worker,
/// read by the app. Saved imports go after [finishedTtl], everything else after [inboxTtl].
class ImportInbox {
  ImportInbox(this.dir);
  final Directory dir;

  static Future<ImportInbox> open() async {
    final docs = await getApplicationDocumentsDirectory();
    return ImportInbox(Directory('${docs.path}/import_inbox'));
  }

  static final _safeId = RegExp(r'^[A-Za-z0-9-]{1,64}$');

  File _file(String id) {
    if (!_safeId.hasMatch(id)) throw ArgumentError.value(id, 'id', 'not an inbox id');
    return File('${dir.path}/$id.json');
  }

  Future<void> put(InboxEntry e) async {
    await dir.create(recursive: true);
    final tmp = File('${dir.path}/${e.id}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    await tmp.writeAsString(jsonEncode(e.toJson()), flush: true);
    await tmp.rename(_file(e.id).path); // atomic: the app never reads half a file
  }

  Future<InboxEntry?> get(String id) async {
    final File f;
    try {
      f = _file(id);
    } on ArgumentError {
      return null;
    }
    return _read(f);
  }

  Future<InboxEntry?> _read(File f) async {
    if (!await f.exists()) return null;
    try {
      return InboxEntry.fromJson(jsonDecode(await f.readAsString()) as Map<String, dynamic>);
    } on Object {
      return null;
    }
  }

  /// Every entry, newest first.
  Future<List<InboxEntry>> list() async {
    if (!await dir.exists()) return const [];
    final out = <InboxEntry>[];
    await for (final f in dir.list()) {
      if (f is File && f.path.endsWith('.json')) {
        if (await _read(f) case final e?) out.add(e);
      }
    }
    return out..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  Future<void> remove(String id) async {
    try {
      final f = _file(id);
      if (await f.exists()) await f.delete();
    } on ArgumentError {
      // not an inbox id: nothing to remove
    }
  }

  /// Deletes saved imports older than [finishedTtl] and the rest older than [inboxTtl] (and
  /// stray temp files). Returns how many entries went.
  Future<int> purge({DateTime? now}) async {
    if (!await dir.exists()) return 0;
    final t = now ?? DateTime.now();
    var n = 0;
    await for (final f in dir.list()) {
      if (f is! File) continue;
      if (!f.path.endsWith('.json')) {
        if ((await f.lastModified()).isBefore(t.subtract(const Duration(hours: 1)))) await f.delete();
        continue;
      }
      final e = await _read(f);
      final ttl = e != null && e.ok && e.savedRecipeId != null ? finishedTtl : inboxTtl;
      final at = e?.updatedAt ?? await f.lastModified();
      if (at.isBefore(t.subtract(ttl))) {
        await f.delete();
        n++;
      }
    }
    return n;
  }

  /// At worker start: imports left queued or running by a worker that was stopped are failed.
  Future<void> failInterrupted() async {
    for (final e in await list()) {
      if (!e.active) continue;
      await put(
        InboxEntry(
          id: e.id,
          source: e.source,
          url: e.url,
          createdAt: e.createdAt,
          updatedAt: DateTime.now().toUtc(),
          failure: ImportFailure.failed,
          message: 'The import was interrupted. Tap Retry to try again.',
          detail: 'The import service stopped before this import finished (stage: ${e.stage ?? 'queued'}).',
        ),
      );
    }
  }
}
