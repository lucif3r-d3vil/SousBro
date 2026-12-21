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
import '../import/video/video_engine.dart';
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
  const DiscoverCache({
    this.fetchedAt,
    this.queries = const [],
    this.videos = const [],
    this.attempts = const [],
    this.lastFailed = false,
  });

  /// When the shown results were found (null: never).
  final DateTime? fetchedAt;
  final List<DiscoverQuery> queries;
  final List<DiscoverVideo> videos;

  /// Successful refreshes in the last day (the rate limit). Failed ones never count.
  final List<DateTime> attempts;

  /// The last refresh failed: a manual refresh always runs.
  final bool lastFailed;

  DiscoverQuery? queryFor(DiscoverVideo v) => queries.where((q) => q.text == v.query).firstOrNull;

  DiscoverCache copyWith({List<DateTime>? attempts, bool? lastFailed}) => DiscoverCache(
    fetchedAt: fetchedAt,
    queries: queries,
    videos: videos,
    attempts: attempts ?? this.attempts,
    lastFailed: lastFailed ?? this.lastFailed,
  );

  Map<String, Object?> toJson() => {
    'fetched_at': fetchedAt?.toUtc().toIso8601String(),
    'queries': [for (final q in queries) q.toJson()],
    'videos': [for (final v in videos) v.toJson()],
    'attempts': [for (final a in attempts) a.toUtc().toIso8601String()],
    'last_failed': lastFailed,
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
    lastFailed: j['last_failed'] == true,
  );
}

// ---------------------------------------------------------------------------------------------
// Results

enum DiscoverStatus {
  ok,

  /// No video engine in this build (not Android).
  noEngine,

  /// The engine (Python + yt-dlp) couldn't be unpacked or started.
  engineInit,

  /// yt-dlp failed for another reason; Details has its stderr.
  ytdlp,

  /// YouTube's bot check or rate limit (429): said honestly, never retried with tricks.
  blocked,

  /// yt-dlp's answer couldn't be read.
  parse,

  /// YouTube didn't answer in time (after one retry with a longer socket timeout).
  timeout,

  /// No connection: verified by a failed request to www.youtube.com/generate_204.
  offline,

  /// Refreshed too recently, or too often today: nothing searched.
  rateLimited,

  /// Nothing to search for.
  noQueries,
  cancelled,
}

class DiscoverRefresh {
  const DiscoverRefresh(this.status, this.cache, {this.details = '', this.message, this.needsEngineUpdate = false});
  final DiscoverStatus status;
  final DiscoverCache cache;

  /// Everything that happened, for the Details panel (never the key: Discover uses none).
  final String details;

  /// yt-dlp's ERROR line, when it gave one.
  final String? message;

  /// The engine is over [DiscoverService.maxEngineAge] old and auto-update is off.
  final bool needsEngineUpdate;

  bool get failed => switch (status) {
    DiscoverStatus.ok || DiscoverStatus.rateLimited || DiscoverStatus.noQueries || DiscoverStatus.cancelled => false,
    _ => true,
  };
}

/// The release date of a yt-dlp version ("2025.11.12" or "2025.11.12.234512"), or null.
DateTime? ytdlpReleaseDate(String? version) {
  final m = RegExp(r'(\d{4})\.(\d{1,2})\.(\d{1,2})').firstMatch(version ?? '');
  if (m == null) return null;
  return DateTime.utc(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}

/// From yt-dlp's verbose stderr: the JS runtime line ("[debug] JS runtimes: quickjs-2025-04-26")
/// and whether a JS challenge was solved during the run.
({String? runtimes, bool invoked}) jsRuntimeUse(String stderr) {
  String? runtimes;
  for (final line in stderr.split('\n')) {
    final i = line.indexOf('JS runtimes:');
    if (i >= 0) runtimes = line.substring(i + 'JS runtimes:'.length).trim();
  }
  final invoked = RegExp(
    r'\[jsc[:\]]|js challenge|solving .*challenge|\bnsig\b|\[ejs\]',
    caseSensitive: false,
  ).hasMatch(stderr);
  return (runtimes: runtimes, invoked: invoked);
}

/// The entries of a search's stdout (one JSON object per line), and how many lines weren't.
({List<Map<String, Object?>> entries, int badLines}) parseSearchOutput(String out) {
  final entries = <Map<String, Object?>>[];
  var bad = 0;
  for (final line in const LineSplitter().convert(out)) {
    final t = line.trim();
    if (t.isEmpty) continue;
    try {
      final j = jsonDecode(t);
      if (j is Map<String, Object?>) {
        entries.add(j);
      } else if (j != null) {
        bad++;
      }
    } on FormatException {
      bad++;
    }
  }
  return (entries: entries, badLines: bad);
}

/// Is www.youtube.com reachable? Any HTTP answer counts; only a failed connection is offline.
Future<bool> youtubeReachable() async {
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 8),
      followRedirects: false,
      validateStatus: (_) => true,
    ),
  );
  try {
    await dio.getUri<void>(Uri.https('www.youtube.com', '/generate_204'));
    return true;
  } on DioException {
    return false;
  } finally {
    dio.close();
  }
}

// ---------------------------------------------------------------------------------------------
// Service

class DiscoverService {
  DiscoverService({
    required this.bridge,
    required this.dir,
    this.thumbnails,
    this.engine,
    Future<bool> Function()? reachable,
    DateTime Function()? now,
  }) : _reachable = reachable ?? youtubeReachable,
       _now = now ?? DateTime.now;

  final VideoBridge bridge;
  final Future<Directory> Function() dir;
  final ThumbnailCache? thumbnails;

  /// yt-dlp updates (Settings > video engine): Discover checks freshness before its first search.
  final VideoEngine? engine;
  final Future<bool> Function() _reachable;
  final DateTime Function() _now;

  static const refreshEvery = Duration(days: 1);
  static const minGap = Duration(minutes: 1);
  static const maxPerDay = 6;
  static const resultsPerQuery = 15;
  static const socketTimeoutSec = 20;
  static const retrySocketTimeoutSec = 40;

  /// The first search of a session also waits for YouTube's first answer on a cold engine.
  static const firstSearchTimeout = Duration(seconds: 90);
  static const searchTimeout = Duration(seconds: 45);

  /// Older than this, yt-dlp is updated before the first search (or flagged, with auto-update off).
  static const maxEngineAge = Duration(days: 30);

  String? _running;
  int _run = 0;
  bool _searchedThisSession = false;
  bool _engineChecked = false;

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

  bool _limited(DiscoverCache c, {required bool manual}) {
    if (manual && c.lastFailed) return false; // a pull after a failure always runs
    final now = _now();
    final today = c.attempts.where((a) => now.difference(a) < const Duration(days: 1)).toList();
    if (today.length >= maxPerDay) return true;
    return today.any((a) => now.difference(a) < minGap);
  }

  /// Runs [queries] (capped at [maxDiscoverQueries]) and caches what they find. The previous
  /// results stay when nothing could be searched. [onStage] gets "Preparing video engine…" and
  /// the like for the screen.
  Future<DiscoverRefresh> refresh(
    List<DiscoverQuery> queries, {
    bool manual = false,
    void Function(String stage)? onStage,
  }) async {
    var cache = await load();
    if (queries.isEmpty) return DiscoverRefresh(DiscoverStatus.noQueries, cache);
    if (_limited(cache, manual: manual)) return DiscoverRefresh(DiscoverStatus.rateLimited, cache);

    final log = DiscoverLog(_now(), entry: manual ? 'Discover, pull to refresh' : 'Discover, opened');
    final outcome = await _search(queries.take(maxDiscoverQueries).toList(), log, onStage);
    final details = log.render();

    if (outcome.status! == DiscoverStatus.cancelled) return DiscoverRefresh(DiscoverStatus.cancelled, cache);
    if (outcome.searched.isEmpty) {
      cache = cache.copyWith(lastFailed: true);
      await _save(cache);
      return DiscoverRefresh(
        outcome.status!,
        cache,
        details: details,
        message: outcome.message,
        needsEngineUpdate: outcome.needsUpdate,
      );
    }
    final now = _now();
    final fresh = DiscoverCache(
      fetchedAt: now,
      queries: outcome.searched,
      videos: outcome.found,
      attempts: [...cache.attempts.where((a) => now.difference(a) < const Duration(days: 1)), now],
    );
    await _save(fresh);
    await thumbnails?.retainOnly({for (final v in outcome.found) v.id});
    return DiscoverRefresh(DiscoverStatus.ok, fresh, details: details, needsEngineUpdate: outcome.needsUpdate);
  }

  /// Settings > Diagnostics: one search, nothing cached, no rate limit; the full Details.
  Future<DiscoverRefresh> diagnose({String query = 'paneer recipe', void Function(String stage)? onStage}) async {
    final log = DiscoverLog(_now(), entry: 'Settings > Diagnostics > Test Discover search');
    final q = DiscoverQuery(text: query, term: query, why: '');
    final outcome = await _search([q], log, onStage, forceEngineCheck: true);
    log.note('Found ${outcome.found.length} videos');
    return DiscoverRefresh(
      outcome.status!,
      DiscoverCache(queries: outcome.searched, videos: outcome.found),
      details: log.render(),
      message: outcome.message,
      needsEngineUpdate: outcome.needsUpdate,
    );
  }

  Future<_Outcome> _search(
    List<DiscoverQuery> queries,
    DiscoverLog log,
    void Function(String stage)? onStage, {
    bool forceEngineCheck = false,
  }) async {
    final stage = onStage ?? (_) {};
    final out = _Outcome();
    log.note('Queries: ${[for (final q in queries) '"${q.text}"'].join(', ')}');

    // 1. Engine ready (first time: unpacks Python, a few seconds).
    try {
      final ready = await bridge.isReady();
      if (!ready) stage('Preparing video engine…');
      final t = Stopwatch()..start();
      await bridge.ensureReady();
      log.note(
        'Engine ready: ${t.elapsedMilliseconds} ms${ready ? ' (already running)' : ' (started, unpacked if needed)'}',
      );
    } on MissingPluginException {
      log.note('Engine: no video bridge in this build');
      return out..status = DiscoverStatus.noEngine;
    } on VideoBridgeCancelled {
      return out..status = DiscoverStatus.cancelled;
    } on VideoBridgeError catch (e) {
      log.note('Engine failed to start: ${e.message}');
      return out
        ..status = DiscoverStatus.engineInit
        ..message = e.message;
    }

    // 2. Engine freshness, once per session.
    if (!_engineChecked || forceEngineCheck) {
      _engineChecked = true;
      out.needsUpdate = await _checkEngine(log, stage);
    }

    // 3. Searches.
    for (final (i, q) in queries.indexed) {
      stage(queries.length == 1 ? 'Searching YouTube…' : 'Searching YouTube (${i + 1}/${queries.length})…');
      final first = !_searchedThisSession;
      var result = await _one(q, log, socket: socketTimeoutSec, overall: first ? firstSearchTimeout : searchTimeout);
      if (result.status == DiscoverStatus.timeout) {
        log.note('Timed out: retrying once with --socket-timeout $retrySocketTimeoutSec');
        result = await _one(q, log, socket: retrySocketTimeoutSec, overall: firstSearchTimeout);
      }
      if (result.status == DiscoverStatus.ok) {
        _searchedThisSession = true;
        out.searched.add(q);
        out.found.addAll(result.videos);
        continue;
      }
      if (result.status == DiscoverStatus.cancelled) return out..status = DiscoverStatus.cancelled;
      out.status ??= result.status;
      out.message ??= result.message;
      // Per-search failures: try the next query. Anything about the engine or the connection: stop.
      if (result.status != DiscoverStatus.ytdlp && result.status != DiscoverStatus.parse) break;
    }
    if (out.searched.isNotEmpty) out.status = DiscoverStatus.ok;
    out.status ??= DiscoverStatus.ytdlp;
    log.note('Result: ${out.status!.name}, ${out.found.length} entries from ${out.searched.length} searches');
    return out;
  }

  /// True when yt-dlp is too old and auto-update is off (the screen offers the button).
  Future<bool> _checkEngine(DiscoverLog log, void Function(String) stage) async {
    String? version;
    try {
      version = await bridge.version();
    } on Object {
      version = null;
    }
    final released = ytdlpReleaseDate(version);
    final age = released == null ? null : _now().difference(released);
    final e = engine;
    final auto = e?.settings.autoUpdate ?? false;
    log.note(
      'yt-dlp ${version ?? 'version unknown'}'
      '${age == null ? '' : ', ${age.inDays} days old'}; auto-update ${auto ? 'on' : 'off'}',
    );
    final stale = age == null || age > maxEngineAge;
    if (e == null) return false;
    if (!auto) {
      if (stale) log.note('Engine update needed (auto-update is off)');
      return stale;
    }
    if (!stale && !e.autoUpdateDue) return false;
    stage('Updating video engine…');
    final t = Stopwatch()..start();
    try {
      final r = await e.updateNow();
      log.note(
        'Engine update: ${t.elapsedMilliseconds} ms, ${r.updated ? 'updated to ${r.version}' : 'already latest (${r.version})'}',
      );
    } on Object catch (err) {
      log.note('Engine update failed after ${t.elapsedMilliseconds} ms: $err');
    }
    return false;
  }

  Future<_One> _one(DiscoverQuery q, DiscoverLog log, {required int socket, required Duration overall}) async {
    final id = 'discover-${++_run}';
    _running = id;
    final SearchRun run;
    try {
      run = await bridge.search(
        q.text,
        limit: resultsPerQuery,
        processId: id,
        socketTimeoutSec: socket,
        overallTimeout: overall,
      );
    } on VideoBridgeCancelled {
      return const _One(DiscoverStatus.cancelled);
    } on MissingPluginException {
      log.note('Search "${q.text}": no video bridge in this build');
      return const _One(DiscoverStatus.noEngine);
    } on VideoEngineInitError catch (e) {
      log.note('Search "${q.text}": engine failed to start: ${e.message}');
      return _One(DiscoverStatus.engineInit, message: e.message);
    } on VideoBridgeError catch (e) {
      log.note('Search "${q.text}": bridge error: ${e.message}');
      return _One(DiscoverStatus.ytdlp, message: e.message);
    } finally {
      _running = null;
    }

    final js = jsRuntimeUse(run.err);
    log.search(q.text, run, socket: socket, overall: overall, js: js);

    if (run.timedOut) {
      log.note('Stopped after the overall timeout (${overall.inSeconds} s)');
      return const _One(DiscoverStatus.timeout, message: 'no answer from YouTube in time');
    }
    if (run.ok) {
      final parsed = parseSearchOutput(run.out);
      if (parsed.entries.isEmpty && parsed.badLines > 0) {
        log.note('Parse error: ${parsed.badLines} lines were not JSON');
        log.stderr(run.out, label: 'stdout (start)', head: true);
        return const _One(DiscoverStatus.parse, message: "yt-dlp's answer couldn't be read");
      }
      if (parsed.badLines > 0) log.note('Skipped ${parsed.badLines} lines that were not JSON');
      final videos = [
        for (final (i, e) in parsed.entries.indexed) ?DiscoverVideo.fromSearchEntry(e, query: q.text, rank: i),
      ];
      log.note('Entries: ${parsed.entries.length}, playable videos: ${videos.length}');
      return _One(DiscoverStatus.ok, videos: videos);
    }

    log.stderr(run.err, label: 'stderr (last 40 lines)');
    final message = cleanYtdlpMessage(run.err);
    final kind = classifyYtdlpError(message);
    switch (kind) {
      case YtdlpRestricted(restriction: Restriction.rateLimit || Restriction.login):
        return _One(DiscoverStatus.blocked, message: message);
      case YtdlpRestricted():
        return _One(DiscoverStatus.ytdlp, message: message);
      case YtdlpNetwork() when message.toLowerCase().contains('timed out'):
        return _One(DiscoverStatus.timeout, message: message);
      case YtdlpNetwork():
        final t = Stopwatch()..start();
        final reachable = await _reachable();
        log.note(
          'Reachability check https://www.youtube.com/generate_204: '
          '${reachable ? 'answered' : 'no connection'} (${t.elapsedMilliseconds} ms)',
        );
        return _One(reachable ? DiscoverStatus.ytdlp : DiscoverStatus.offline, message: message);
      case YtdlpOther():
        return _One(DiscoverStatus.ytdlp, message: message.isEmpty ? 'yt-dlp exited with an error' : message);
    }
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

class _Outcome {
  DiscoverStatus? status;
  String? message;
  bool needsUpdate = false;
  final searched = <DiscoverQuery>[];
  final found = <DiscoverVideo>[];
}

class _One {
  const _One(this.status, {this.message, this.videos = const []});
  final DiscoverStatus status;
  final String? message;
  final List<DiscoverVideo> videos;
}

/// Discover's Details: plain text, every phase with its time. Never a key (Discover uses none).
class DiscoverLog {
  DiscoverLog(DateTime start, {required String entry}) : _t = Stopwatch()..start() {
    _lines
      ..add('Entry point: $entry')
      ..add('Started: ${start.toUtc().toIso8601String()}');
  }

  final Stopwatch _t;
  final _lines = <String>[];

  void note(String s) => _lines.add('[${_t.elapsedMilliseconds} ms] $s');

  void search(
    String query,
    SearchRun run, {
    required int socket,
    required Duration overall,
    required ({String? runtimes, bool invoked}) js,
  }) {
    note('Search "$query"');
    _lines
      ..add('  yt-dlp ${run.ytdlpVersion ?? '?'}; socket timeout $socket s, overall ${overall.inSeconds} s')
      ..add('  options: ${run.args.join(' ')}');
    if (run.command.isNotEmpty) _lines.add('  command: ${run.command.join(' ')}');
    _lines
      ..add(
        '  timings: start → first output ${run.firstOutputMs == null ? '(none)' : '${run.firstOutputMs} ms'}'
        ' → exit ${run.exitMs ?? '?'} ms',
      )
      ..add(
        '  exit: ${run.timedOut
            ? 'stopped (overall timeout)'
            : run.ok
            ? 'ok (${run.exitCode ?? 0})'
            : 'error'}',
      )
      ..add('  JS runtime: ${js.runtimes ?? 'not reported'}; JS used during search: ${js.invoked ? 'yes' : 'no'}');
  }

  void stderr(String text, {required String label, bool head = false}) {
    final lines = const LineSplitter().convert(text.trim());
    if (lines.isEmpty) {
      _lines.add('  $label: (empty)');
      return;
    }
    final part = head ? lines.take(40) : lines.skip(lines.length > 40 ? lines.length - 40 : 0);
    _lines
      ..add('  $label:')
      ..addAll([for (final l in part) '    $l']);
  }

  String render() => _lines.join('\n');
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
