/// Discover's searches and their cache on disk. A refresh runs at most [maxDiscoverQueries]
/// yt-dlp searches (metadata only, no downloads), only from the Discover screen: automatically at
/// most once a day when it opens, or by pull-to-refresh, within [DiscoverService.maxPerDay].
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../import/video/video_bridge.dart';
import '../import/video/ytdlp_errors.dart';
import 'discover_feedback.dart';
import 'discover_queries.dart';
import 'discover_video.dart';

// ---------------------------------------------------------------------------------------------
// Settings

class DiscoverSettings {
  DiscoverSettings(this._prefs);
  final SharedPreferences _prefs;

  static const showKey = 'discover_show';
  static const languagesKey = 'discover_languages';
  static const feedbackKey = 'discover_feedback'; // on the phone only, not in backups

  bool get show => _prefs.getBool(showKey) ?? true;
  Future<void> setShow(bool on) => _prefs.setBool(showKey, on);

  /// "en", "hi", "mr". All three by default; Hindi and Marathi searches still need saved recipes
  /// in that language while English is on.
  Set<String> get languages => (_prefs.getStringList(languagesKey) ?? const ['en', 'hi', 'mr']).toSet();
  Future<void> setLanguages(Set<String> langs) => _prefs.setStringList(languagesKey, [
    for (final l in const ['en', 'hi', 'mr'])
      if (langs.contains(l)) l,
  ]);

  DiscoverFeedback get feedback => DiscoverFeedback.decode(_prefs.getString(feedbackKey));
  Future<void> setFeedback(DiscoverFeedback f) => _prefs.setString(feedbackKey, f.encode());
}

// ---------------------------------------------------------------------------------------------
// Cache

class DiscoverCache {
  const DiscoverCache({this.fetchedAt, this.queries = const [], this.videos = const [], this.attempts = const []});

  /// When the shown results were found (null: never).
  final DateTime? fetchedAt;
  final List<DiscoverQuery> queries;
  final List<DiscoverVideo> videos;

  /// Refreshes in the last day, successful or not (the rate limit).
  final List<DateTime> attempts;

  DiscoverQuery? queryFor(DiscoverVideo v) => queries.where((q) => q.text == v.query).firstOrNull;

  Map<String, Object?> toJson() => {
    'fetched_at': fetchedAt?.toUtc().toIso8601String(),
    'queries': [for (final q in queries) q.toJson()],
    'videos': [for (final v in videos) v.toJson()],
    'attempts': [for (final a in attempts) a.toUtc().toIso8601String()],
  };

  static DiscoverCache fromJson(Map<String, Object?> j) => DiscoverCache(
    fetchedAt: DateTime.tryParse(j['fetched_at'] as String? ?? ''),
    queries: [
      for (final q in (j['queries'] as List? ?? const []))
        if (q is Map<String, Object?>) DiscoverQuery.fromJson(q),
    ],
    videos: [
      for (final v in (j['videos'] as List? ?? const []))
        if (v is Map<String, Object?>) ?DiscoverVideo.fromJson(v),
    ],
    attempts: [
      for (final a in (j['attempts'] as List? ?? const []))
        if (a is String) ?DateTime.tryParse(a),
    ],
  );
}

enum DiscoverStatus {
  ok,

  /// No connection: the cached results stay.
  offline,

  /// YouTube refused the phone (bot check, rate limit): said honestly, never retried with tricks.
  blocked,

  /// Every search failed for another reason.
  failed,

  /// Refreshed too recently, or too often today: nothing searched.
  rateLimited,

  /// No video engine (not Android).
  unavailable,

  /// Nothing to search for.
  noQueries,
  cancelled,
}

class DiscoverRefresh {
  const DiscoverRefresh(this.status, this.cache);
  final DiscoverStatus status;
  final DiscoverCache cache;
}

class DiscoverService {
  DiscoverService({required this.bridge, required this.dir, this.thumbnails, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final VideoBridge bridge;
  final Future<Directory> Function() dir;
  final ThumbnailCache? thumbnails;
  final DateTime Function() _now;

  static const refreshEvery = Duration(days: 1);
  static const minGap = Duration(minutes: 1);
  static const maxPerDay = 6;
  static const resultsPerQuery = 15;

  String? _running;
  int _run = 0;

  Future<File> _file() async => File('${(await dir()).path}/cache.json');

  Future<DiscoverCache> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return const DiscoverCache();
      return DiscoverCache.fromJson(jsonDecode(await f.readAsString()) as Map<String, Object?>);
    } on Object {
      return const DiscoverCache(); // damaged: start over
    }
  }

  Future<void> _save(DiscoverCache c) async {
    final f = await _file();
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(c.toJson()));
    await tmp.rename(f.path);
  }

  /// The automatic refresh: never fetched, or the results are a day old.
  bool isDue(DiscoverCache c) => c.fetchedAt == null || _now().difference(c.fetchedAt!) >= refreshEvery;

  /// Why a refresh can't run now, or null.
  bool _limited(DiscoverCache c) {
    final now = _now();
    final today = c.attempts.where((a) => now.difference(a) < const Duration(days: 1)).toList();
    if (today.length >= maxPerDay) return true;
    return today.any((a) => now.difference(a) < minGap);
  }

  /// Runs [queries] (capped at [maxDiscoverQueries]) and caches what they find. The previous
  /// results stay when nothing could be searched.
  Future<DiscoverRefresh> refresh(List<DiscoverQuery> queries) async {
    var cache = await load();
    if (queries.isEmpty) return DiscoverRefresh(DiscoverStatus.noQueries, cache);
    if (_limited(cache)) return DiscoverRefresh(DiscoverStatus.rateLimited, cache);
    final now = _now();
    final attempts = [...cache.attempts.where((a) => now.difference(a) < const Duration(days: 1)), now];
    cache = DiscoverCache(fetchedAt: cache.fetchedAt, queries: cache.queries, videos: cache.videos, attempts: attempts);
    await _save(cache);

    final run = ++_run;
    final found = <DiscoverVideo>[];
    final searched = <DiscoverQuery>[];
    DiscoverStatus? stop;
    var failures = 0;
    for (final q in queries.take(maxDiscoverQueries)) {
      final id = 'discover-$run-${searched.length + failures}';
      _running = id;
      try {
        final entries = await bridge.search(q.text, limit: resultsPerQuery, processId: id);
        searched.add(q);
        for (final (i, e) in entries.indexed) {
          final v = DiscoverVideo.fromSearchEntry(e, query: q.text, rank: i);
          if (v != null) found.add(v);
        }
      } on VideoBridgeCancelled {
        stop = DiscoverStatus.cancelled;
      } on MissingPluginException {
        stop = DiscoverStatus.unavailable;
      } on VideoBridgeError catch (e) {
        failures++;
        stop = switch (classifyYtdlpError(e.message)) {
          YtdlpNetwork() => DiscoverStatus.offline,
          YtdlpRestricted() => DiscoverStatus.blocked,
          YtdlpOther() => null, // this search failed; try the next one
        };
      } finally {
        _running = null;
      }
      if (stop != null) break;
    }
    if (stop == DiscoverStatus.cancelled || searched.isEmpty) {
      return DiscoverRefresh(stop ?? DiscoverStatus.failed, cache);
    }
    final fresh = DiscoverCache(fetchedAt: now, queries: searched, videos: found, attempts: attempts);
    await _save(fresh);
    await thumbnails?.retainOnly({for (final v in found) v.id});
    return DiscoverRefresh(DiscoverStatus.ok, fresh);
  }

  /// Stops the search that is running (the screen closed).
  Future<void> cancel() async {
    final id = _running;
    if (id != null) await bridge.cancel(id);
  }

  /// Discover turned off: results and thumbnails are deleted.
  Future<void> clear() async {
    final d = await dir();
    if (await d.exists()) await d.delete(recursive: true);
  }
}

// ---------------------------------------------------------------------------------------------
// Thumbnails

/// Card thumbnails from i.ytimg.com only (the URL is built from a validated video id), fetched
/// only while the Discover screen is open, without cookies. Cached next to the results, each
/// at most [maxBytes], all together at most [maxTotalBytes] (oldest deleted first), and deleted
/// with the results they belong to.
class ThumbnailCache {
  ThumbnailCache({required this.dir, Future<List<int>?> Function(Uri url)? fetch}) : _fetch = fetch ?? _dioFetch;

  final Future<Directory> Function() dir;
  final Future<List<int>?> Function(Uri url) _fetch;

  static const host = 'i.ytimg.com';
  static const maxBytes = 200 * 1024;
  static const maxTotalBytes = 10 * 1024 * 1024;

  final _pending = <String, Future<File?>>{};

  Future<Directory> _thumbs() async => Directory('${(await dir()).path}/thumbs');

  /// The cached thumbnail of [v], fetched first if needed; null when it can't be had.
  Future<File?> get(DiscoverVideo v) => _pending[v.id] ??= _get(v).whenComplete(() {
    _pending.remove(v.id);
  });

  Future<File?> _get(DiscoverVideo v) async {
    final dir = await _thumbs();
    final file = File('${dir.path}/${v.id}.jpg');
    if (await file.exists()) return file;
    final url = v.thumbnailUrl;
    if (url.scheme != 'https' || url.host != host) return null;
    final List<int>? bytes;
    try {
      bytes = await _fetch(url);
    } on Object {
      return null;
    }
    if (bytes == null || bytes.isEmpty || bytes.length > maxBytes) return null;
    await dir.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    await _trim(dir);
    return file;
  }

  Future<void> _trim(Directory dir) async {
    final files = [
      for (final e in dir.listSync())
        if (e is File) e,
    ]..sort((a, b) => a.statSync().modified.compareTo(b.statSync().modified));
    var total = files.fold<int>(0, (n, f) => n + f.lengthSync());
    for (final f in files) {
      if (total <= maxTotalBytes) break;
      total -= f.lengthSync();
      await f.delete();
    }
  }

  /// Deletes the thumbnails of videos no longer in the results.
  Future<void> retainOnly(Set<String> ids) async {
    final dir = await _thumbs();
    if (!await dir.exists()) return;
    for (final e in dir.listSync()) {
      final name = e.uri.pathSegments.last;
      if (e is File && !ids.contains(name.replaceAll(RegExp(r'\.jpg$'), ''))) await e.delete();
    }
  }

  static final _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 10),
      responseType: ResponseType.bytes,
      followRedirects: false,
      validateStatus: (s) => s == 200,
    ),
  );

  static Future<List<int>?> _dioFetch(Uri url) async {
    final r = await _dio.getUri<List<int>>(url);
    final type = r.headers.value('content-type') ?? '';
    return type.startsWith('image/') ? r.data : null;
  }
}
