/// A Discover result: the yt-dlp search metadata a card needs, and the filters that decide which
/// results are shown.
library;

import '../askbro/ask_query.dart';
import '../askbro/ingredient_rules.dart';
import '../import/video/video_importer.dart' show maxVideoMinutes;
import 'discover_feedback.dart';

final _videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');

class DiscoverVideo {
  const DiscoverVideo({
    required this.id,
    required this.title,
    required this.query,
    this.channel,
    this.channelId,
    this.durationSec,
    this.description,
    this.short = false,
    this.rank = 0,
  });

  /// YouTube's 11-character video id.
  final String id;
  final String title;
  final String? channel;
  final String? channelId;
  final int? durationSec;

  /// The snippet search returns (often empty).
  final String? description;
  final bool short;

  /// The [DiscoverQuery.text] that found it, and its place in those results (0 = first).
  final String query;
  final int rank;

  String get url => short ? 'https://www.youtube.com/shorts/$id' : 'https://www.youtube.com/watch?v=$id';

  /// Built from the validated id, so the app only ever loads thumbnails from i.ytimg.com.
  Uri get thumbnailUrl => Uri.https('i.ytimg.com', '/vi/$id/mqdefault.jpg');

  String get channelKey => channelId ?? channel ?? '';

  /// One entry of yt-dlp's flat search, or null when it isn't a playable video.
  static DiscoverVideo? fromSearchEntry(Map<String, Object?> e, {required String query, int rank = 0}) {
    final id = e['id'];
    final title = (e['title'] as String?)?.trim();
    if (id is! String || !_videoId.hasMatch(id) || title == null || title.isEmpty) return null;
    final live = e['live_status'];
    if (live == 'is_live' || live == 'is_upcoming') return null;
    final url = e['url'] as String? ?? '';
    final duration = e['duration'];
    return DiscoverVideo(
      id: id,
      title: title,
      channel: (e['channel'] ?? e['uploader']) as String?,
      channelId: (e['channel_id'] ?? e['uploader_id']) as String?,
      durationSec: duration is num ? duration.round() : null,
      description: e['description'] as String?,
      short: url.contains('/shorts/'),
      query: query,
      rank: rank,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'channel': channel,
    'channel_id': channelId,
    'duration': durationSec,
    'description': description,
    'short': short,
    'query': query,
    'rank': rank,
  };

  static DiscoverVideo? fromJson(Map<String, Object?> j) {
    final id = j['id'];
    if (id is! String || !_videoId.hasMatch(id)) return null;
    return DiscoverVideo(
      id: id,
      title: j['title'] as String? ?? '',
      channel: j['channel'] as String?,
      channelId: j['channel_id'] as String?,
      durationSec: j['duration'] as int?,
      description: j['description'] as String?,
      short: j['short'] as bool? ?? false,
      query: j['query'] as String? ?? '',
      rank: j['rank'] as int? ?? 0,
    );
  }
}

/// The video id of a YouTube link (watch, shorts, live, embed, youtu.be), or null.
String? youtubeVideoId(String? url) {
  final uri = url == null ? null : Uri.tryParse(url.trim());
  if (uri == null) return null;
  final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^(www|m|music)\.'), '');
  String? id;
  if (host == 'youtu.be') {
    id = uri.pathSegments.firstOrNull;
  } else if (host == 'youtube.com' || host == 'youtube-nocookie.com') {
    final seg = uri.pathSegments;
    if (seg.firstOrNull == 'watch') {
      id = uri.queryParameters['v'];
    } else if (seg.length >= 2 && const {'shorts', 'live', 'embed', 'v'}.contains(seg.first)) {
      id = seg[1];
    }
  }
  return id != null && _videoId.hasMatch(id) ? id : null;
}

// ---------------------------------------------------------------------------------------------
// Filters: no AI, a few keyword lists.

/// Words that make a title look like cooking.
final _foodWords = RegExp(
  r'\b(recipes?|cook(ing|ed)?|kitchen|dish(es)?|curry|curries|masala|bake[ds]?|baking|how to make|homemade|'
  r'breakfast|lunch|dinner|snacks?|desserts?|sweets?|cake|cookies?|bread|soup|salad|sabzi|sabji|bhaji|dal|daal|'
  r'paratha|roti|chapati|biryani|pulao|rice|khichdi|chutney|pickle|achar|ladoo|laddu|halwa|kheer|thali|'
  r'tikka|kebab|pasta|noodles?|pizza|sandwich|burger|tadka|fry|fried|roast(ed)?|grill(ed)?|stew|gravy|'
  r'pancakes?|smoothie|drink|chai|tea|coffee|meal ?prep|banane ki vidhi|kaise banaye|kaise banate|vidhi|'
  r'ingredients?)\b',
  caseSensitive: false,
);

/// Devanagari cooking words (no word boundaries in Dart regex for these).
final _foodWordsDevanagari = RegExp('रेसिपी|रेसिपे|विधि|बनाने|बनाएं|पाककृती|पाककला|कृती|नाश्ता|भाजी|मसाला|खाना');

/// Videos about food that aren't a recipe.
final _notRecipe = RegExp(
  r'\b(mukbang|prank|unboxing|reaction|reacts?|vlogs?|reviews?|taste test|challenge|trailer|song|lyrics?|'
  r'news|podcast|interview|food tour|ranking|tier list)\b',
  caseSensitive: false,
);

/// A cheap check that [v] is a cooking video: a cooking word in the title (or the description
/// snippet), and nothing like "mukbang" or "review" in the title.
bool looksLikeRecipe(DiscoverVideo v) {
  if (_notRecipe.hasMatch(v.title)) return false;
  final text = '${v.title}\n${v.description ?? ''}';
  return _foodWords.hasMatch(text) || _foodWordsDevanagari.hasMatch(text);
}

/// Why [v] is left out, or null to show it.
String? discoverRejection(
  DiscoverVideo v, {
  required Set<String> importedIds,
  required DiscoverFeedback feedback,
  AskDiet? diet,
  List<String> avoid = const [],
}) {
  if (importedIds.contains(v.id)) return 'already imported';
  if (feedback.hidden.contains(v.id)) return 'not interested';
  if (feedback.isChannelMuted(v.channelKey)) return 'channel muted';
  if (v.durationSec != null && v.durationSec! > maxVideoMinutes * 60) return 'over $maxVideoMinutes min';
  final avoided = avoidHit('${v.title} ; ${v.description ?? ''}', avoid);
  if (avoided != null) return 'avoid: $avoided';
  final conflict = dietViolation(v.title, diet);
  if (conflict != null) return conflict;
  if (!looksLikeRecipe(v)) return 'not a recipe';
  return null;
}

/// The cards to show: [videos] without rejections, one per id, at most 3 per channel, best first
/// (higher in its search, channels marked "Not interested" lower).
List<DiscoverVideo> pickDiscoverVideos(
  Iterable<DiscoverVideo> videos, {
  required Set<String> importedIds,
  required DiscoverFeedback feedback,
  AskDiet? diet,
  List<String> avoid = const [],
  int limit = 40,
}) {
  final seen = <String>{};
  final ok = [
    for (final v in videos)
      if (seen.add(v.id) &&
          discoverRejection(v, importedIds: importedIds, feedback: feedback, diet: diet, avoid: avoid) == null)
        v,
  ];
  double score(DiscoverVideo v) => feedback.channelWeight(v.channelKey) / (1 + v.rank);
  final order = {for (final (i, v) in ok.indexed) v.id: i};
  ok.sort((a, b) {
    final c = score(b).compareTo(score(a));
    return c != 0 ? c : order[a.id]!.compareTo(order[b.id]!);
  });
  final perChannel = <String, int>{};
  return [
    for (final v in ok)
      if ((perChannel[v.channelKey] = (perChannel[v.channelKey] ?? 0) + 1) <= 3) v,
  ].take(limit).toList();
}
