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

  /// Updates yt-dlp from its GitHub releases. Returns (updated, version).
  Future<({bool updated, String? version})> update({String channel = 'stable'});
}

class MethodChannelVideoBridge implements VideoBridge {
  MethodChannelVideoBridge([MethodChannel? channel]) : _ch = channel ?? const MethodChannel('dev.sousbro.app/video');
  final MethodChannel _ch;

  Future<T?> _call<T>(String method, [Map<String, Object?>? args]) async {
    try {
      return await _ch.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      if (e.code == 'cancelled') throw const VideoBridgeCancelled();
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
  Future<({bool updated, String? version})> update({String channel = 'stable'}) async {
    final r = await _call<Map<Object?, Object?>>('update', {'channel': channel});
    return (updated: r?['updated'] == true, version: r?['version'] as String?);
  }
}
