/// A per-import log of AI provider calls, for the import's Details and (debug/profile builds)
/// logcat. It records what was sent and what came back (phase, endpoint, part sizes, status,
/// provider message, timing, exception), never the API key, auth headers or media bytes.
/// Every URL is cut down to host + path: signed CDN links and Files API upload URLs carry
/// tokens in their query strings.
library;

import 'package:flutter/foundation.dart';

final _urlRe = RegExp(r'''https?://[^\s"'<>)\]},]+''', caseSensitive: false);

/// `https://host/path?token=x#y` -> `https://host/path`. Userinfo, query and fragment go.
String redactUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return url.split(RegExp('[?#]')).first;
  return '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}${uri.path}';
}

/// Redacts every URL inside free text (exception messages often embed the request URI).
String scrubUrls(String text) => text.replaceAllMapped(_urlRe, (m) => redactUrl(m[0]!));

class AiTrace {
  AiTrace({Iterable<String> secrets = const [], this.echo = !kReleaseMode})
    : _secrets = [
        for (final s in secrets)
          if (s.isNotEmpty) s,
      ];

  final List<String> _secrets;
  final bool echo;
  final _lines = <String>[];
  final _clock = Stopwatch()..start();

  List<String> get lines => List.unmodifiable(_lines);
  bool get isEmpty => _lines.isEmpty;

  /// Adds one line, made safe: URLs redacted, any secret replaced, kept short.
  void add(String line) {
    var safe = scrubUrls(line);
    for (final s in _secrets) {
      safe = safe.replaceAll(s, '***');
    }
    if (safe.length > 600) safe = '${safe.substring(0, 600)}…';
    final stamped = '+${(_clock.elapsedMilliseconds / 1000).toStringAsFixed(1)}s $safe';
    _lines.add(stamped);
    if (echo) debugPrint('[sousbro.ai] $stamped');
  }

  @override
  String toString() => _lines.join('\n');
}

String formatBytes(int n) =>
    n < 1024 * 1024 ? '${(n / 1024).toStringAsFixed(0)} KB' : '${(n / 1048576).toStringAsFixed(1)} MB';

String formatElapsed(Duration d) => '${(d.inMilliseconds / 1000).toStringAsFixed(1)}s';
