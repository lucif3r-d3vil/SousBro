/// yt-dlp error text -> what happened. Port of `classify_ytdlp_error` in
/// the Python server's sousbro/importers/video.py.
library;

/// Why a platform won't show this video to the phone. Becomes a `blocked` result.
enum Restriction { private, age, audience, login, rateLimit }

sealed class YtdlpErrorKind {
  const YtdlpErrorKind();
}

class YtdlpRestricted extends YtdlpErrorKind {
  const YtdlpRestricted(this.restriction);
  final Restriction restriction;
}

/// The network failed (offline, timeout, DNS, 5xx).
class YtdlpNetwork extends YtdlpErrorKind {
  const YtdlpNetwork();
}

/// Anything else: removed video, extractor broken, unsupported URL.
class YtdlpOther extends YtdlpErrorKind {
  const YtdlpOther();
}

// Checked in order against the lowercased message. "age" is matched as phrases only: a bare
// "age" would also hit "page" and "message".
const _restrictionMarkers = <(Restriction, List<String>)>[
  (Restriction.private, ['private video', 'video is private', 'account is private']),
  (Restriction.age, ['age-restricted', 'age restricted', 'confirm your age', 'inappropriate for some users']),
  (Restriction.audience, [
    "isn't available to everyone",
    'is not available to everyone',
    "can't be seen by certain audiences",
    'cannot be seen by certain audiences',
  ]),
  (Restriction.login, [
    'login required',
    'behind the login',
    'log in',
    'sign in',
    'requested content is not available',
    'use --cookies',
    'cookies-from-browser',
  ]),
  (Restriction.rateLimit, ['rate-limit reached', 'rate limit reached', 'too many requests', 'http error 429']),
];

const _networkMarkers = [
  'timed out',
  'connection refused',
  'connection reset',
  'connection aborted',
  'remote end closed connection',
  'network is unreachable',
  'no route to host',
  'name or service not known',
  'temporary failure in name resolution',
  'nodename nor servname',
  'no address associated with hostname', // Android's resolver
  'urlopen error',
  'http error 5',
];

final _ansi = RegExp(r'\x1b\[[0-9;]*m');

/// Strip colour codes and the "ERROR: " prefix, keep the first 300 chars.
String cleanYtdlpMessage(String message) {
  var m = message.replaceAll(_ansi, '').trim();
  // stderr can hold several lines; the ERROR line is the one that matters.
  final errorLine = m.split('\n').lastWhere((l) => l.startsWith('ERROR: '), orElse: () => m);
  m = errorLine.startsWith('ERROR: ') ? errorLine.substring(7) : errorLine;
  return m.length > 300 ? m.substring(0, 300) : m;
}

YtdlpErrorKind classifyYtdlpError(String message) {
  final lower = message.toLowerCase();
  for (final (kind, markers) in _restrictionMarkers) {
    if (markers.any(lower.contains)) return YtdlpRestricted(kind);
  }
  if (_networkMarkers.any(lower.contains)) return const YtdlpNetwork();
  return const YtdlpOther();
}
