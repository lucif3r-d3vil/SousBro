/// Dart side of the Kotlin VideoBridge (android/.../VideoBridge.kt): yt-dlp via youtubedl-android.
library;

import 'dart:convert';

import 'package:flutter/services.dart';

/// yt-dlp reported an error. [message] is its stderr, for `classifyYtdlpError`.
class VideoBridgeError implements Exception {
  const VideoBridgeError(this.message);
  final String message;
  @override
  String toString() => 'VideoBridgeError: $message';
}

/// The video engine (bundled Python + yt-dlp) couldn't be unpacked or started. A
/// [VideoBridgeError], so callers that only know that one still catch it.
class VideoEngineInitError extends VideoBridgeError {
  const VideoEngineInitError(super.message);
  @override
  String toString() => 'VideoEngineInitError: $message';
}

/// One yt-dlp search as it ran: never a thrown yt-dlp error, so Discover can say what happened.
class SearchRun {
  const SearchRun({
    required this.ok,
    this.out = '',
    this.err = '',
    this.exitCode,
    this.timedOut = false,
    this.firstOutputMs,
    this.exitMs,
    this.args = const [],
    this.command = const [],
    this.ytdlpVersion,
  });

  /// yt-dlp exited with 0.
  final bool ok;

  /// stdout: one JSON entry per line (`--print "%()j"`).
  final String out;

  /// stderr (verbose, last 32 KB).
  final String err;
  final int? exitCode;

  /// Stopped by the overall timeout.
  final bool timedOut;

  /// From start: the first stdout line (YouTube answered), and the exit.
  final int? firstOutputMs;
  final int? exitMs;

  /// The options SousBro passed, and the full command (with the library's own options) when known.
  final List<String> args;
  final List<String> command;
  final String? ytdlpVersion;

  static SearchRun fromMap(Map<Object?, Object?> m) {
    List<String> strings(Object? l) => [
      if (l is List)
        for (final x in l) '$x',
    ];
    return SearchRun(
      ok: m['ok'] == true,
      out: m['out'] as String? ?? '',
      err: m['err'] as String? ?? '',
      exitCode: (m['exitCode'] as num?)?.toInt(),
      timedOut: m['timedOut'] == true,
      firstOutputMs: (m['firstOutputMs'] as num?)?.toInt(),
      exitMs: (m['exitMs'] as num?)?.toInt(),
      args: strings(m['args']),
      command: strings(m['command']),
      ytdlpVersion: m['ytdlpVersion'] as String?,
    );
  }
}

/// The yt-dlp process was stopped by [VideoBridge.cancel].
class VideoBridgeCancelled implements Exception {
  const VideoBridgeCancelled();
}

/// The video engine. One [processId] per import, so cancel and cleanup hit only that import.
abstract interface class VideoBridge {
  /// True once the engine is unpacked in this process (no "preparing" stage needed).
  Future<bool> isReady();

  /// Unpacks the bundled Python on first use. Returns the yt-dlp version.
  Future<String?> ensureReady();

  /// yt-dlp metadata (raw JSON map). No download.
  Future<Map<String, Object?>> getInfo(String url, {required String processId});

  /// Discover: yt-dlp's flat YouTube search for [query], at most [limit] (≤ 20) entries of raw
  /// metadata, no downloads. A yt-dlp failure comes back in the [SearchRun]; a search running
  /// longer than [overallTimeout] is stopped (`timedOut`). Throws [VideoEngineInitError] when the
  /// engine can't start and [VideoBridgeCancelled] on [cancel].
  Future<SearchRun> search(
    String query, {
    required int limit,
    required String processId,
    int socketTimeoutSec = 20,
    Duration overallTimeout = const Duration(seconds: 90),
  });

  /// Downloads one file picked by yt-dlp's [format] selector and [sort] order (no merging, no
  /// ffmpeg) into this import's cache folder as `<name>.<ext>`, and returns its path. Over
  /// [maxBytes] it fails without downloading.
  Future<String> download(
    String url, {
    required String processId,
    required String name,
    required String format,
    required String sort,
    required int maxBytes,
  });

  Future<void> cancel(String processId);

  /// Deletes this import's temp files. Safe to call when there are none.
  Future<void> cleanup(String processId);

  Future<String?> version();

  /// The media file's length in seconds (MediaMetadataRetriever), or null.
  Future<double?> probeDuration(String path);

  /// SHA-256 of a file, lowercase hex.
  Future<String> sha256(String path);

  /// Keeps this import's downloads for a retry of [importId] (see [findRetained]).
  Future<void> retain(String processId, String importId);

  /// A `<name>.<ext>` kept from an earlier try of [importId], or null.
  Future<String?> findRetained(String importId, String name);

  /// Deletes kept downloads older than [maxAge].
  Future<void> purgeRetained(Duration maxAge);

  /// Deletes the downloads kept for a retry of [importId] (its entry was cleared).
  Future<void> discardRetained(String importId);

  /// On-device OCR of about [fps] frames per second (at most [maxFrames]), near-identical frames
  /// skipped. [dataPath] holds `tessdata/`; every file in [hashes] is checked first.
  Future<OcrFrames> ocrFrames(
    String path, {
    required String processId,
    required String dataPath,
    required String languages,
    required Map<String, String> hashes,
    int maxFrames = 60,
    double fps = 1,
  });

  /// Updates yt-dlp from its GitHub releases. Returns (updated, version).
  Future<({bool updated, String? version})> update({String channel = 'stable'});
}

/// What [VideoBridge.ocrFrames] read.
class OcrFrames {
  const OcrFrames({required this.frames, required this.kept, required this.texts});
  final int frames;
  final int kept;
  final List<String> texts;
}

class MethodChannelVideoBridge implements VideoBridge {
  MethodChannelVideoBridge([MethodChannel? channel]) : _ch = channel ?? const MethodChannel('dev.sousbro.app/video');
  final MethodChannel _ch;

  Future<T?> _call<T>(String method, [Map<String, Object?>? args]) async {
    try {
      return await _ch.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      if (e.code == 'cancelled') throw const VideoBridgeCancelled();
      if (e.code == 'init') throw VideoEngineInitError(e.message ?? 'the video engine could not start');
      throw VideoBridgeError(e.message ?? e.code);
    }
  }

  @override
  Future<bool> isReady() async => await _call<bool>('isReady') ?? false;

  @override
  Future<String?> ensureReady() => _call<String>('ensureReady');

  @override
  Future<Map<String, Object?>> getInfo(String url, {required String processId}) async {
    final out = await _call<String>('getInfo', {'url': url, 'processId': processId});
    final Object? data;
    try {
      data = jsonDecode(out ?? '');
    } on FormatException {
      throw const VideoBridgeError('yt-dlp returned no metadata');
    }
    if (data is! Map<String, Object?>) throw const VideoBridgeError('yt-dlp returned no metadata');
    return data;
  }

  @override
  Future<SearchRun> search(
    String query, {
    required int limit,
    required String processId,
    int socketTimeoutSec = 20,
    Duration overallTimeout = const Duration(seconds: 90),
  }) async {
    final out = await _call<Map<Object?, Object?>>('search', {
      'query': query,
      'limit': limit,
      'processId': processId,
      'socketTimeout': socketTimeoutSec,
      'overallTimeoutMs': overallTimeout.inMilliseconds,
    });
    if (out == null) throw const VideoBridgeError('the video engine returned nothing');
    return SearchRun.fromMap(out);
  }

  @override
  Future<String> download(
    String url, {
    required String processId,
    required String name,
    required String format,
    required String sort,
    required int maxBytes,
  }) async {
    final path = await _call<String>('download', {
      'url': url,
      'processId': processId,
      'name': name,
      'format': format,
      'sort': sort,
      'maxBytes': maxBytes,
    });
    if (path == null || path.isEmpty) throw const VideoBridgeError('download produced no file');
    return path;
  }

  @override
  Future<void> cancel(String processId) => _call<bool>('cancel', {'processId': processId});

  @override
  Future<void> cleanup(String processId) => _call<bool>('cleanup', {'processId': processId});

  @override
  Future<String?> version() => _call<String>('version');

  @override
  Future<double?> probeDuration(String path) async => (await _call<num>('probeDuration', {'path': path}))?.toDouble();

  @override
  Future<String> sha256(String path) async => await _call<String>('sha256', {'path': path}) ?? '';

  @override
  Future<void> retain(String processId, String importId) =>
      _call<bool>('retain', {'processId': processId, 'importId': importId});

  @override
  Future<String?> findRetained(String importId, String name) =>
      _call<String>('findRetained', {'importId': importId, 'name': name});

  @override
  Future<void> purgeRetained(Duration maxAge) => _call<int>('purgeRetained', {'maxAgeMs': maxAge.inMilliseconds});

  @override
  Future<void> discardRetained(String importId) => _call<bool>('discardRetained', {'importId': importId});

  @override
  Future<OcrFrames> ocrFrames(
    String path, {
    required String processId,
    required String dataPath,
    required String languages,
    required Map<String, String> hashes,
    int maxFrames = 60,
    double fps = 1,
  }) async {
    final r = await _call<Map<Object?, Object?>>('ocrFrames', {
      'path': path,
      'processId': processId,
      'dataPath': dataPath,
      'languages': languages,
      'hashes': hashes,
      'maxFrames': maxFrames,
      'fps': fps,
    });
    return OcrFrames(
      frames: (r?['frames'] as num?)?.toInt() ?? 0,
      kept: (r?['kept'] as num?)?.toInt() ?? 0,
      texts: [for (final t in r?['texts'] as List? ?? const []) '$t'],
    );
  }

  @override
  Future<({bool updated, String? version})> update({String channel = 'stable'}) async {
    final r = await _call<Map<Object?, Object?>>('update', {'channel': channel});
    return (updated: r?['updated'] == true, version: r?['version'] as String?);
  }
}
