import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../data/recipe.dart';
import 'import_service.dart';

/// How long an unopened result waits in the inbox.
const inboxTtl = Duration(days: 7);

/// The result of one background import, handed from the import worker to the app.
///
/// - share + ok: the recipe is already saved ([savedRecipeId]); the app opens its editor.
/// - paste + ok: [recipe] is an unsaved draft; the app opens review, and only Save stores it.
/// - failed: [message] and [detail] (with the Details header and AI trace).
class InboxEntry {
  const InboxEntry({
    required this.id,
    required this.source,
    required this.url,
    required this.createdAt,
    this.recipe,
    this.savedRecipeId,
    this.title,
    this.failure,
    this.message,
    this.detail,
  });

  final String id;
  final ImportSource source;
  final String url;
  final DateTime createdAt;
  final Recipe? recipe;
  final String? savedRecipeId;

  /// The recipe's title (for the notification), when it worked.
  final String? title;
  final ImportFailure? failure;
  final String? message;
  final String? detail;

  bool get ok => failure == null;

  Map<String, Object?> toJson() => {
    'id': id,
    'source': source.name,
    'url': url,
    'created_at': createdAt.toUtc().toIso8601String(),
    'recipe': ?recipe?.toJson(),
    'extraction_method': ?recipe?.extractionMethod,
    'saved_recipe_id': savedRecipeId,
    'title': title,
    'failure': failure?.name,
    'message': message,
    'detail': detail,
  };

  factory InboxEntry.fromJson(Map<String, dynamic> j) {
    final failure = j['failure'] as String?;
    return InboxEntry(
      id: j['id'] as String,
      source: ImportSource.values.byName(j['source'] as String),
      url: j['url'] as String,
      createdAt: DateTime.parse(j['created_at'] as String),
      recipe: j['recipe'] == null
          ? null
          : Recipe.fromJson(j['recipe'] as Map<String, dynamic>, extractionMethod: j['extraction_method'] as String?),
      savedRecipeId: j['saved_recipe_id'] as String?,
      title: j['title'] as String?,
      failure: failure == null
          ? null
          : ImportFailure.values.firstWhere((f) => f.name == failure, orElse: () => ImportFailure.failed),
      message: j['message'] as String?,
      detail: j['detail'] as String?,
    );
  }
}

/// Results of background imports, one JSON file each in app storage (not the DB): written by
/// the import worker, read and removed by the app. Unopened entries go after [inboxTtl].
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
    final tmp = File('${dir.path}/${e.id}.tmp');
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
    if (!await f.exists()) return null;
    try {
      return InboxEntry.fromJson(jsonDecode(await f.readAsString()) as Map<String, dynamic>);
    } on Object {
      return null;
    }
  }

  Future<void> remove(String id) async {
    try {
      final f = _file(id);
      if (await f.exists()) await f.delete();
    } on ArgumentError {
      // not an inbox id: nothing to remove
    }
  }

  /// Deletes entries older than [inboxTtl] (and stray temp files). Returns how many went.
  Future<int> purge({DateTime? now}) async {
    if (!await dir.exists()) return 0;
    final cutoff = (now ?? DateTime.now()).subtract(inboxTtl);
    var n = 0;
    await for (final f in dir.list()) {
      if (f is! File) continue;
      if ((await f.lastModified()).isBefore(cutoff)) {
        await f.delete();
        n++;
      }
    }
    return n;
  }
}
