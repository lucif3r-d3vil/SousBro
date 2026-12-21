import 'dart:convert';

/// What "Not interested" (and Import) taught Discover. Kept in shared_preferences on the phone,
/// not in backups.
class DiscoverFeedback {
  const DiscoverFeedback({this.hidden = const {}, this.terms = const {}, this.channels = const {}});

  /// Video ids never shown again: marked "Not interested" or already sent to Import.
  final Set<String> hidden;

  /// "Not interested" count per query term and per channel.
  final Map<String, int> terms;
  final Map<String, int> channels;

  /// Hidden ids kept, newest last.
  static const maxHidden = 500;

  /// Three "Not interested" on one channel or term: it isn't searched or shown again.
  static const muteAfter = 3;

  /// Halves a term's weight per "Not interested": 1, 0.5, 0.33…
  double termWeight(String term) => 1 / (1 + (terms[term] ?? 0));
  double channelWeight(String channel) => 1 / (1 + (channels[channel] ?? 0));

  bool isMuted(String term) => (terms[term] ?? 0) >= muteAfter;
  bool isChannelMuted(String channel) => channel.isNotEmpty && (channels[channel] ?? 0) >= muteAfter;

  DiscoverFeedback notInterested(String videoId, {required String term, String? channel}) => DiscoverFeedback(
    hidden: _capped({...hidden, videoId}),
    terms: {...terms, term: (terms[term] ?? 0) + 1},
    channels: channel == null || channel.isEmpty ? channels : {...channels, channel: (channels[channel] ?? 0) + 1},
  );

  DiscoverFeedback imported(String videoId) =>
      DiscoverFeedback(hidden: _capped({...hidden, videoId}), terms: terms, channels: channels);

  static Set<String> _capped(Set<String> ids) =>
      ids.length <= maxHidden ? ids : ids.skip(ids.length - maxHidden).toSet();

  String encode() => jsonEncode({'hidden': hidden.toList(), 'terms': terms, 'channels': channels});

  static DiscoverFeedback decode(String? raw) {
    if (raw == null || raw.isEmpty) return const DiscoverFeedback();
    try {
      final j = jsonDecode(raw) as Map<String, Object?>;
      Map<String, int> counts(Object? m) => {
        if (m is Map)
          for (final e in m.entries)
            if (e.key is String && e.value is int) e.key as String: e.value as int,
      };
      return DiscoverFeedback(
        hidden: {
          for (final id in (j['hidden'] as List? ?? const []))
            if (id is String) id,
        },
        terms: counts(j['terms']),
        channels: counts(j['channels']),
      );
    } on Object {
      return const DiscoverFeedback();
    }
  }
}
