import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/askbro/ask_query.dart';
import 'package:sousbro/backup/backup_format.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/discover/discover_feedback.dart';
import 'package:sousbro/discover/discover_queries.dart';
import 'package:sousbro/discover/discover_service.dart';
import 'package:sousbro/discover/discover_video.dart';
import 'package:sousbro/discover/taste_profile.dart';
import 'package:sousbro/import/ingredients.dart';
import 'package:sousbro/import/video/video_bridge.dart';

Recipe _r(
  String id,
  List<String> lines, {
  String? title,
  int? total,
  String? meal,
  String? cuisine,
  String? lang,
  String? mark,
  String? source,
  DateTime? deleted,
}) => Recipe(
  id: id,
  title: title ?? id,
  totalMin: total,
  mealType: meal,
  cuisine: cuisine,
  language: lang,
  dietMark: mark,
  sourceUrl: source,
  ingredientGroups: [
    IngredientGroup(items: [for (final l in lines) parseIngredient(l)]),
  ],
  steps: const [RecipeStep(text: 'Cook')],
  createdAt: DateTime.utc(2026, 1, 1),
  updatedAt: DateTime.utc(2026, 1, 1),
  deletedAt: deleted,
);

DiscoverVideo _v(
  String id, {
  String title = 'Paneer butter masala recipe',
  String? channel = 'Cook Club',
  int? duration = 400,
  String? description,
  String query = 'paneer recipe',
  int rank = 0,
}) => DiscoverVideo(
  id: id,
  title: title,
  channel: channel,
  channelId: channel == null ? null : 'UC-$channel',
  durationSec: duration,
  description: description,
  query: query,
  rank: rank,
);

List<String> _ids(Iterable<DiscoverVideo> vs) => [for (final v in vs) v.id];

/// Answers searches from [results] by query text; [errors] throw instead.
class _FakeBridge implements VideoBridge {
  _FakeBridge({this.results = const {}, this.errors = const {}});
  final Map<String, List<Map<String, Object?>>> results;
  final Map<String, Object> errors;
  final searched = <String>[];
  final cancelled = <String>[];

  @override
  Future<List<Map<String, Object?>>> search(String query, {required int limit, required String processId}) async {
    searched.add(query);
    final e = errors[query];
    if (e != null) throw e;
    return results[query] ?? const [];
  }

  @override
  Future<void> cancel(String processId) async => cancelled.add(processId);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

Map<String, Object?> _entry(
  String id,
  String title, {
  num? duration = 300,
  String channel = 'Cook Club',
  String? url,
}) => {
  'id': id,
  'title': title,
  'channel': channel,
  'channel_id': 'UC-$channel',
  'duration': duration,
  'url': url ?? 'https://www.youtube.com/watch?v=$id',
};

void main() {
  group('taste profile', () {
    test('counts cuisines, hero ingredients, veg share, speed and languages', () {
      final p = TasteProfile.build(
        [
          _r('a', ['200 g paneer', '1 onion', 'salt'], cuisine: 'Maharashtrian', meal: 'Breakfast', total: 20),
          _r('b', ['250 g paneer cubes', '2 tomatoes'], cuisine: 'maharashtrian', total: 25, lang: 'hi'),
          _r('c', ['1 cup poha', '1 potato'], cuisine: 'Gujarati', meal: 'breakfast', total: 60, lang: 'mr-IN'),
          _r('d', ['500 g chicken'], title: 'चिकन करी', cuisine: 'Punjabi', total: 15),
          _r('gone', ['paneer'], deleted: DateTime.utc(2026, 2, 1)),
        ],
        diet: AskDiet.veg,
        avoid: ['peanuts'],
      );
      expect(p.recipeCount, 4);
      expect(p.cuisines.first, ('maharashtrian', 2));
      expect(p.ingredients.first, ('paneer', 2));
      expect(p.ingredients.map((e) => e.$1), isNot(contains('onion'))); // pantry basics never count
      expect(p.mealTypes.first, ('breakfast', 2));
      expect(p.vegShare, 0.75);
      expect(p.quickShare, 0.75);
      expect(p.prefersQuick, isTrue);
      expect(p.languages, {'en': 1, 'hi': 2, 'mr': 1}); // Devanagari title without language: Hindi
      expect(p.leansVeg, isTrue); // the diet set in Preferences wins
      expect(p.avoid, ['peanuts']);
    });

    test('leans veg only with enough mostly-veg saves and no diet set', () {
      final veg = [
        for (var i = 0; i < 5; i++) _r('v$i', ['paneer']),
      ];
      expect(TasteProfile.build(veg).leansVeg, isTrue);
      expect(TasteProfile.build(veg.take(3)).leansVeg, isFalse);
      expect(TasteProfile.build(veg, diet: AskDiet.nonVeg).leansVeg, isFalse);
    });
  });

  group('queries', () {
    final saves = [
      for (var i = 0; i < 4; i++) _r('p$i', ['paneer', 'peas'], cuisine: 'Maharashtrian', meal: 'breakfast', total: 20),
      for (var i = 0; i < 3; i++) _r('c$i', ['chicken'], cuisine: 'Punjabi', total: 20),
      for (var i = 0; i < 2; i++) _r('h$i', ['mushroom', 'peanuts'], lang: 'hi', total: 20),
    ];

    test('3 to 5 queries with why lines, quick when the user cooks quick', () {
      final qs = buildDiscoverQueries(TasteProfile.build(saves));
      expect(qs.length, inInclusiveRange(3, maxDiscoverQueries));
      expect(qs.map((q) => q.text), contains('quick paneer recipe'));
      expect(qs.map((q) => q.text), contains('maharashtrian recipe'));
      expect(qs.firstWhere((q) => q.term == 'paneer').why, 'Because you save a lot of paneer');
      // Hindi version of the strongest query, as the user saves Hindi recipes; not Marathi.
      expect(qs.where((q) => q.language == 'hi').single.text, 'quick paneer recipe in hindi');
      expect(qs.where((q) => q.language == 'mr'), isEmpty);
    });

    test('never searches the avoid list or against the diet', () {
      final qs = buildDiscoverQueries(TasteProfile.build(saves, diet: AskDiet.veg, avoid: ['paneer']));
      final terms = qs.map((q) => q.term);
      expect(terms, isNot(contains('paneer')));
      expect(terms, isNot(contains('chicken')));
      expect(qs.map((q) => q.text), contains('veg maharashtrian recipe'));
    });

    test('languages setting: Hindi off drops it; English off keeps only language versions', () {
      final p = TasteProfile.build(saves);
      expect(buildDiscoverQueries(p, languages: {'en', 'mr'}).where((q) => q.language != 'en'), isEmpty);
      final hiOnly = buildDiscoverQueries(p, languages: {'hi'});
      expect(hiOnly, isNotEmpty);
      expect(hiOnly.every((q) => q.language == 'hi' && q.text.endsWith(' in hindi')), isTrue);
    });

    test('Not interested lowers a term, three times mutes it', () {
      final p = TasteProfile.build(saves);
      final first = buildDiscoverQueries(p).first.term;
      expect(first, 'paneer');
      var fb = const DiscoverFeedback().notInterested('aaaaaaaaaaa', term: 'paneer');
      expect(fb.termWeight('paneer'), 0.5);
      expect(buildDiscoverQueries(p, feedback: fb).first.term, isNot('paneer'));
      fb = fb.notInterested('bbbbbbbbbbb', term: 'paneer').notInterested('ccccccccccc', term: 'paneer');
      expect(buildDiscoverQueries(p, feedback: fb).map((q) => q.term), isNot(contains('paneer')));
    });

    test('few saves: starter queries', () {
      final qs = buildDiscoverQueries(
        TasteProfile.build([
          _r('x', ['rice']),
        ], diet: AskDiet.veg),
      );
      expect(qs.length, 3);
      expect(qs.first.text, 'easy veg dinner recipe');
      expect(qs.every((q) => q.why == 'Popular easy recipes to start with'), isTrue);
    });
  });

  group('videos and filters', () {
    test('parses flat search entries, skipping live and bad ids', () {
      final v = DiscoverVideo.fromSearchEntry(
        _entry('dQw4w9WgXcQ', 'Poha recipe', url: 'https://www.youtube.com/shorts/dQw4w9WgXcQ', duration: 45.4),
        query: 'q',
      )!;
      expect(v.short, isTrue);
      expect(v.durationSec, 45);
      expect(v.url, 'https://www.youtube.com/shorts/dQw4w9WgXcQ');
      expect(v.thumbnailUrl.toString(), 'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg');
      expect(
        DiscoverVideo.fromSearchEntry({..._entry('dQw4w9WgXcQ', 'x'), 'live_status': 'is_live'}, query: 'q'),
        isNull,
      );
      expect(DiscoverVideo.fromSearchEntry(_entry('../etc', 'x'), query: 'q'), isNull);
    });

    test('youtubeVideoId reads every link shape', () {
      for (final url in [
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ&si=x',
        'https://m.youtube.com/shorts/dQw4w9WgXcQ',
        'https://youtu.be/dQw4w9WgXcQ?t=3',
        'https://www.youtube.com/live/dQw4w9WgXcQ',
      ]) {
        expect(youtubeVideoId(url), 'dQw4w9WgXcQ', reason: url);
      }
      expect(youtubeVideoId('https://example.com/watch?v=dQw4w9WgXcQ'), isNull);
      expect(youtubeVideoId(null), isNull);
    });

    test('drops duplicates, imported, hidden, too long, avoid, diet and non-food', () {
      const fb = DiscoverFeedback(hidden: {'hidden00000'});
      String? why(DiscoverVideo v, {AskDiet? diet, List<String> avoid = const []}) =>
          discoverRejection(v, importedIds: {'imported000'}, feedback: fb, diet: diet, avoid: avoid);
      expect(why(_v('imported000')), 'already imported');
      expect(why(_v('hidden00000')), 'not interested');
      expect(why(_v('long0000000', duration: 16 * 60)), 'over 15 min');
      expect(why(_v('fine0000000', duration: 15 * 60)), isNull); // the import limit itself is fine
      expect(why(_v('short000000', duration: 40)), isNull); // Shorts stay
      expect(why(_v('nuts0000000', title: 'Peanut chikki recipe'), avoid: ['peanuts']), 'avoid: peanuts');
      expect(why(_v('desc0000000', description: 'with shengdana'), avoid: ['peanuts']), 'avoid: peanuts');
      expect(why(_v('chicken0000', title: 'Chicken curry recipe'), diet: AskDiet.veg), 'not vegetarian');
      expect(why(_v('eggless0000', title: 'Eggless cake recipe'), diet: AskDiet.veg), isNull);
      expect(why(_v('mukbang0000', title: 'Spicy noodle mukbang')), 'not a recipe');
      expect(why(_v('music000000', title: 'Top 10 songs of 2026')), 'not a recipe');
      expect(why(_v('hindi000000', title: 'पनीर की रेसिपी')), isNull);
    });

    test('pick: one per id, channel down-weighting and mute, 3 per channel', () {
      final vs = [
        _v('a0000000000', channel: 'A', rank: 0),
        _v('a0000000000', channel: 'A', rank: 0),
        _v('b0000000000', channel: 'B', rank: 0),
        for (var i = 0; i < 5; i++) _v('c000000000$i', channel: 'C', rank: 2 + i),
      ];
      var picked = pickDiscoverVideos(vs, importedIds: const {}, feedback: const DiscoverFeedback());
      expect(_ids(picked).first, 'a0000000000');
      expect(_ids(picked).where((id) => id == 'a0000000000').length, 1);
      expect(picked.where((v) => v.channel == 'C').length, 3);

      final once = const DiscoverFeedback().notInterested('zzzzzzzzzzz', term: 'x', channel: 'UC-A');
      picked = pickDiscoverVideos(vs, importedIds: const {}, feedback: once);
      expect(_ids(picked).take(2), ['b0000000000', 'a0000000000']); // A's channel halved

      final muted = once
          .notInterested('yyyyyyyyyyy', term: 'x', channel: 'UC-A')
          .notInterested('xxxxxxxxxxx', term: 'x', channel: 'UC-A');
      picked = pickDiscoverVideos(vs, importedIds: const {}, feedback: muted);
      expect(_ids(picked), isNot(contains('a0000000000')));
    });
  });

  group('feedback', () {
    test('round-trips and caps hidden ids', () {
      var fb = const DiscoverFeedback();
      for (var i = 0; i < DiscoverFeedback.maxHidden + 10; i++) {
        fb = fb.imported('id$i');
      }
      expect(fb.hidden.length, DiscoverFeedback.maxHidden);
      expect(fb.hidden.contains('id0'), isFalse);
      fb = fb.notInterested('x', term: 'paneer', channel: 'UC-A');
      final back = DiscoverFeedback.decode(fb.encode());
      expect(back.terms, {'paneer': 1});
      expect(back.channels, {'UC-A': 1});
      expect(back.hidden, fb.hidden);
      expect(DiscoverFeedback.decode('not json').hidden, isEmpty);
    });

    test('Discover settings are backed up, its feedback is not', () {
      expect(backupSettingKeys, containsAll(['discover_show', 'discover_languages']));
      expect(backupSettingKeys, isNot(contains('discover_feedback')));
    });
  });

  group('service', () {
    late Directory dir;
    late DateTime now;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('discover');
      now = DateTime.utc(2026, 12, 21, 9);
    });
    tearDown(() => dir.deleteSync(recursive: true));

    DiscoverService service(VideoBridge bridge, {ThumbnailCache? thumbs}) =>
        DiscoverService(bridge: bridge, dir: () async => dir, now: () => now, thumbnails: thumbs);

    const q1 = DiscoverQuery(text: 'quick paneer recipe', term: 'paneer', why: 'w1');
    const q2 = DiscoverQuery(text: 'poha recipe', term: 'poha', why: 'w2');

    test('searches each query once, caches to disk and is due again after a day', () async {
      final bridge = _FakeBridge(
        results: {
          'quick paneer recipe': [_entry('aaaaaaaaaaa', 'Paneer recipe'), _entry('bbbbbbbbbbb', 'Paneer tikka')],
          'poha recipe': [_entry('ccccccccccc', 'Poha recipe')],
        },
      );
      final s = service(bridge);
      expect(s.isDue(await s.load()), isTrue);
      final r = await s.refresh([q1, q2]);
      expect(r.status, DiscoverStatus.ok);
      expect(bridge.searched, ['quick paneer recipe', 'poha recipe']);
      final cached = await service(bridge).load();
      expect(_ids(cached.videos), ['aaaaaaaaaaa', 'bbbbbbbbbbb', 'ccccccccccc']);
      expect(cached.queryFor(cached.videos.last)!.why, 'w2');
      expect(s.isDue(cached), isFalse);
      now = now.add(const Duration(hours: 24));
      expect(s.isDue(cached), isTrue);
    });

    test('hard caps: 5 searches per refresh, a minute apart, 6 a day', () async {
      final bridge = _FakeBridge();
      final s = service(bridge);
      final many = [for (var i = 0; i < 8; i++) DiscoverQuery(text: 'q$i', term: 't$i', why: '')];
      expect((await s.refresh(many)).status, DiscoverStatus.ok);
      expect(bridge.searched.length, maxDiscoverQueries);
      expect((await s.refresh([q1])).status, DiscoverStatus.rateLimited);
      expect(bridge.searched.length, maxDiscoverQueries);
      for (var i = 0; i < DiscoverService.maxPerDay - 1; i++) {
        now = now.add(const Duration(minutes: 2));
        expect((await s.refresh([q1])).status, DiscoverStatus.ok, reason: 'refresh ${i + 2}');
      }
      now = now.add(const Duration(minutes: 2));
      expect((await s.refresh([q1])).status, DiscoverStatus.rateLimited);
      now = now.add(const Duration(days: 1));
      expect((await s.refresh([q1])).status, DiscoverStatus.ok);
    });

    test('offline and blocked stop at once and keep the cached results', () async {
      final ok = _FakeBridge(
        results: {
          'poha recipe': [_entry('ccccccccccc', 'Poha recipe')],
        },
      );
      await service(ok).refresh([q2]);

      now = now.add(const Duration(days: 1));
      final offline = _FakeBridge(
        errors: {
          'quick paneer recipe': const VideoBridgeError(
            '<urlopen error [Errno 7] No address associated with hostname>',
          ),
        },
      );
      var r = await service(offline).refresh([q1, q2]);
      expect(r.status, DiscoverStatus.offline);
      expect(offline.searched, ['quick paneer recipe']);
      expect(_ids(r.cache.videos), ['ccccccccccc']);

      now = now.add(const Duration(minutes: 5));
      final blocked = _FakeBridge(
        errors: {'quick paneer recipe': const VideoBridgeError("Sign in to confirm you're not a bot")},
      );
      r = await service(blocked).refresh([q1, q2]);
      expect(r.status, DiscoverStatus.blocked);
      expect(blocked.searched.length, 1);
      expect(_ids(r.cache.videos), ['ccccccccccc']);

      now = now.add(const Duration(minutes: 5));
      final noEngine = _FakeBridge(errors: {'quick paneer recipe': MissingPluginException()});
      expect((await service(noEngine).refresh([q1])).status, DiscoverStatus.unavailable);
    });

    test('one failing search does not stop the others', () async {
      final bridge = _FakeBridge(
        errors: {'quick paneer recipe': const VideoBridgeError('ERROR: something odd')},
        results: {
          'poha recipe': [_entry('ccccccccccc', 'Poha recipe')],
        },
      );
      final r = await service(bridge).refresh([q1, q2]);
      expect(r.status, DiscoverStatus.ok);
      expect(_ids(r.cache.videos), ['ccccccccccc']);
      expect(r.cache.queries.single.text, 'poha recipe');
    });

    test('a damaged cache file starts over; clear deletes everything', () async {
      File('${dir.path}/cache.json').writeAsStringSync('{oops');
      final s = service(_FakeBridge());
      expect((await s.load()).videos, isEmpty);
      await s.clear();
      expect(dir.existsSync(), isFalse);
      dir.createSync(); // for tearDown
    });

    test('thumbnails: only i.ytimg.com, size-capped, cached, evicted with the results', () async {
      final fetched = <Uri>[];
      var size = 1000;
      final thumbs = ThumbnailCache(
        dir: () async => dir,
        fetch: (url) async {
          fetched.add(url);
          return List.filled(size, 1);
        },
      );
      final a = await thumbs.get(_v('aaaaaaaaaaa'));
      expect(a, isNotNull);
      expect(fetched.single.toString(), 'https://i.ytimg.com/vi/aaaaaaaaaaa/mqdefault.jpg');
      await thumbs.get(_v('aaaaaaaaaaa'));
      expect(fetched.length, 1); // from disk

      size = ThumbnailCache.maxBytes + 1;
      expect(await thumbs.get(_v('bbbbbbbbbbb')), isNull);
      expect(File('${dir.path}/thumbs/bbbbbbbbbbb.jpg').existsSync(), isFalse);

      // A refresh keeps only the thumbnails of the new results.
      final bridge = _FakeBridge(
        results: {
          'poha recipe': [_entry('ccccccccccc', 'Poha recipe')],
        },
      );
      await service(bridge, thumbs: thumbs).refresh([q2]);
      expect(File('${dir.path}/thumbs/aaaaaaaaaaa.jpg').existsSync(), isFalse);
    });

    test('cancel stops the running search', () async {
      final bridge = _FakeBridge(errors: {'quick paneer recipe': const VideoBridgeCancelled()});
      final r = await service(bridge).refresh([q1, q2]);
      expect(r.status, DiscoverStatus.cancelled);
      expect(bridge.searched.length, 1);
    });
  });
}
