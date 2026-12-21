import 'dart:convert';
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
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/import/video/video_bridge.dart';
import 'package:sousbro/import/video/video_engine.dart';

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

/// A scripted video engine. Each query answers with its [runs] in order (the last one repeats);
/// a run may be an [Exception] to throw. [calls] records the order of engine calls.
class _FakeBridge implements VideoBridge {
  _FakeBridge({Map<String, List<Object>>? runs, this.ready = true, this.initError, this.ytdlpVersion = '2026.12.12'})
    : runs = runs ?? {};
  final Map<String, List<Object>> runs;
  bool ready;
  final Object? initError;
  String? ytdlpVersion;
  final calls = <String>[];
  final searches = <({String query, int socket, Duration overall})>[];
  final cancelled = <String>[];

  List<String> get searched => [for (final s in searches) s.query];

  @override
  Future<bool> isReady() async {
    calls.add('isReady');
    return ready;
  }

  @override
  Future<String?> ensureReady() async {
    calls.add('ensureReady');
    if (initError != null) throw initError!;
    ready = true;
    return ytdlpVersion;
  }

  @override
  Future<String?> version() async {
    calls.add('version');
    return ytdlpVersion;
  }

  @override
  Future<({bool updated, String? version})> update({String channel = 'stable'}) async {
    calls.add('update');
    ytdlpVersion = '2026.12.20';
    return (updated: true, version: ytdlpVersion);
  }

  @override
  Future<SearchRun> search(
    String query, {
    required int limit,
    required String processId,
    int socketTimeoutSec = 20,
    Duration overallTimeout = const Duration(seconds: 90),
  }) async {
    calls.add('search');
    searches.add((query: query, socket: socketTimeoutSec, overall: overallTimeout));
    final list = runs[query] ?? const [];
    final n = searches.where((s) => s.query == query).length - 1;
    final r = list.isEmpty ? _ok(const []) : list[n < list.length ? n : list.length - 1];
    if (r is SearchRun) return r;
    throw r;
  }

  @override
  Future<void> cancel(String processId) async => cancelled.add(processId);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

const _verbose =
    '[debug] Command-line config: [...]\n'
    '[debug] yt-dlp version stable@2026.12.12 from yt-dlp/yt-dlp\n'
    '[debug] JS runtimes: quickjs-2025-04-26\n'
    '[youtube:search] query "paneer recipe" page 1: Downloading API JSON\n';

SearchRun _ok(List<Map<String, Object?>> entries) => SearchRun(
  ok: true,
  exitCode: 0,
  out: entries.map(jsonEncode).join('\n'),
  err: _verbose,
  firstOutputMs: 1800,
  exitMs: 2100,
  args: const ['ytsearch15:q', '--flat-playlist'],
  ytdlpVersion: '2026.12.12',
);

SearchRun _fail(String stderr) => SearchRun(ok: false, err: '$_verbose$stderr', exitMs: 900);

const _timedOut = SearchRun(ok: false, timedOut: true, exitMs: 90000);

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

  group('real search output (fixture)', () {
    final out = File('test/fixtures/discover/ytsearch_flat_print.jsonl').readAsStringSync();

    test('parses every line of a real --print "%()j" run', () {
      final parsed = parseSearchOutput(out);
      expect(parsed.entries.length, 15);
      expect(parsed.badLines, 0);
      final videos = [
        for (final (i, e) in parsed.entries.indexed) ?DiscoverVideo.fromSearchEntry(e, query: 'paneer recipe', rank: i),
      ];
      expect(videos.length, 15);
      final v = videos.first;
      expect(v.id, 'fixVideo_00');
      expect(v.title, 'Cloudberry paneer tikka');
      expect(v.channel, 'Example Kitchen 1');
      expect(v.channelId, 'UCexampleChannel00000001');
      expect(v.durationSec, 525);
      expect(v.thumbnailUrl.host, 'i.ytimg.com');
      expect(v.thumbnailUrl.toString(), contains('sqp=invented0')); // the 360 px one
      expect(v.url, 'https://www.youtube.com/watch?v=fixVideo_00');
      // Round-trips through the cache.
      expect(DiscoverVideo.fromJson(v.toJson())!.thumbnailUrl, v.thumbnailUrl);
    });

    test('edge shapes: missing duration/thumbnail, live, upcoming, uploader only, junk lines', () {
      final first = jsonDecode(out.split('\n').first) as Map<String, Object?>;
      Map<String, Object?> variant(String id, Map<String, Object?> changes) =>
          {...first, 'id': id, 'url': 'https://www.youtube.com/watch?v=$id', ...changes}
            ..removeWhere((k, v) => changes.containsKey(k) && v == null);
      final lines = [
        jsonEncode(variant('noDuration1', {'duration': null, 'thumbnails': null})),
        jsonEncode(variant('liveVideo01', {'live_status': 'is_live'})),
        jsonEncode(variant('upcoming001', {'live_status': 'is_upcoming'})),
        jsonEncode(variant('uploaderOnl', {'channel': null, 'channel_id': null})),
        jsonEncode(
          variant('otherThumb1', {
            'thumbnails': [
              {'url': 'https://evil.example/vi/otherThumb1/x.jpg', 'width': 360},
              {'url': 'https://i.ytimg.com/vi/someoneElse/x.jpg', 'width': 360},
            ],
          }),
        ),
        'null',
        'WARNING: not json',
        '',
      ].join('\n');
      final parsed = parseSearchOutput(lines);
      expect(parsed.entries.length, 5);
      expect(parsed.badLines, 1);
      final vs = {for (final e in parsed.entries) ?DiscoverVideo.fromSearchEntry(e, query: 'q')}.toList();
      expect(_ids(vs), ['noDuration1', 'uploaderOnl', 'otherThumb1']);
      expect(vs[0].durationSec, isNull);
      expect(vs[0].thumbnailUrl.toString(), 'https://i.ytimg.com/vi/noDuration1/mqdefault.jpg');
      expect(vs[1].channel, 'Example Kitchen 1'); // from uploader
      expect(vs[1].channelId, '@examplekitchen1');
      expect(vs[2].thumbnailUrl.toString(), 'https://i.ytimg.com/vi/otherThumb1/mqdefault.jpg');
    });

    test('JS runtime from verbose stderr', () {
      expect(jsRuntimeUse(_verbose), (runtimes: 'quickjs-2025-04-26', invoked: false));
      expect(jsRuntimeUse('[debug] JS runtimes: none\n').runtimes, 'none');
      expect(jsRuntimeUse('[youtube] [jsc:quickjs] Solving JS challenges using quickjs').invoked, isTrue);
      expect(jsRuntimeUse('').runtimes, isNull);
      expect(ytdlpReleaseDate('2025.11.12'), DateTime.utc(2025, 11, 12));
      expect(ytdlpReleaseDate('2026.01.03.232205'), DateTime.utc(2026, 1, 3));
      expect(ytdlpReleaseDate(null), isNull);
    });
  });

  group('service', () {
    late Directory dir;
    late DateTime now;
    late SharedPreferences prefs;
    setUp(() async {
      dir = Directory.systemTemp.createTempSync('discover');
      now = DateTime.utc(2026, 12, 21, 9);
      SharedPreferences.setMockInitialValues({'video_last_update_check': now.millisecondsSinceEpoch});
      prefs = await SharedPreferences.getInstance();
    });
    tearDown(() => dir.deleteSync(recursive: true));

    var reachableCalls = 0;
    DiscoverService service(
      VideoBridge bridge, {
      ThumbnailCache? thumbs,
      bool reachable = true,
      bool withEngine = true,
    }) => DiscoverService(
      bridge: bridge,
      dir: () async => dir,
      now: () => now,
      thumbnails: thumbs,
      engine: withEngine ? VideoEngine(bridge, VideoEngineSettings(prefs), now: () => now) : null,
      reachable: () async {
        reachableCalls++;
        return reachable;
      },
    );

    const q1 = DiscoverQuery(text: 'quick paneer recipe', term: 'paneer', why: 'w1');
    const q2 = DiscoverQuery(text: 'poha recipe', term: 'poha', why: 'w2');

    test('searches each query once, caches to disk and is due again after a day', () async {
      final bridge = _FakeBridge(
        runs: {
          'quick paneer recipe': [
            _ok([_entry('aaaaaaaaaaa', 'Paneer recipe'), _entry('bbbbbbbbbbb', 'Paneer tikka')]),
          ],
          'poha recipe': [
            _ok([_entry('ccccccccccc', 'Poha recipe')]),
          ],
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

    test(
      'engine order: ready check, start with "Preparing", then searches; timings and JS runtime in Details',
      () async {
        final bridge = _FakeBridge(
          ready: false,
          runs: {
            'poha recipe': [
              _ok([_entry('ccccccccccc', 'Poha recipe')]),
            ],
          },
        );
        final stages = <String>[];
        final r = await service(bridge).refresh([q2], onStage: stages.add);
        expect(bridge.calls.take(3), ['isReady', 'ensureReady', 'version']);
        expect(bridge.calls.last, 'search');
        expect(stages, ['Preparing video engine…', 'Searching YouTube…']);
        expect(r.details, contains('Engine ready:'));
        expect(r.details, contains('start → first output 1800 ms → exit 2100 ms'));
        expect(r.details, contains('JS runtime: quickjs-2025-04-26; JS used during search: no'));
        expect(r.details, contains('Entry point: Discover, opened'));
        expect(r.details, isNot(contains('Preparing')));
      },
    );

    test('first search gets the long overall timeout, later ones the short one; socket 20 s', () async {
      final bridge = _FakeBridge();
      final s = service(bridge);
      await s.refresh([q1, q2]);
      expect(bridge.searches.map((x) => x.overall), [
        DiscoverService.firstSearchTimeout,
        DiscoverService.searchTimeout,
      ]);
      expect(bridge.searches.map((x) => x.socket), [20, 20]);
    });

    test('a timeout is retried once with --socket-timeout 40, then reported as timeout', () async {
      var bridge = _FakeBridge(
        runs: {
          'quick paneer recipe': [
            _timedOut,
            _ok([_entry('aaaaaaaaaaa', 'Paneer recipe')]),
          ],
        },
      );
      var r = await service(bridge).refresh([q1]);
      expect(r.status, DiscoverStatus.ok);
      expect(bridge.searches.map((x) => x.socket), [20, 40]);

      now = now.add(const Duration(days: 1));
      bridge = _FakeBridge(
        runs: {
          'quick paneer recipe': [
            _fail('ERROR: Unable to download API page: timed out (caused by TransportError(\'timed out\'))'),
          ],
        },
      );
      r = await service(bridge).refresh([q1, q2]);
      expect(r.status, DiscoverStatus.timeout);
      expect(bridge.searched, ['quick paneer recipe', 'quick paneer recipe']); // retried, then stopped
      expect(r.details, contains('retrying once with --socket-timeout 40'));
      expect(reachableCalls, 0); // a timeout is not "offline"
    });

    test('offline only when www.youtube.com is unreachable; otherwise the yt-dlp error', () async {
      const refused = 'ERROR: Unable to download API page: [Errno 111] Connection refused';
      var bridge = _FakeBridge(
        runs: {
          'quick paneer recipe': [_fail(refused)],
        },
      );
      var r = await service(bridge, reachable: false).refresh([q1, q2]);
      expect(r.status, DiscoverStatus.offline);
      expect(bridge.searched, ['quick paneer recipe']);
      expect(r.details, contains('generate_204: no connection'));

      bridge = _FakeBridge(
        runs: {
          'quick paneer recipe': [_fail(refused)],
        },
      );
      r = await service(bridge).refresh([q1], manual: true);
      expect(r.status, DiscoverStatus.ytdlp);
      expect(r.message, contains('Connection refused'));
      expect(r.details, contains('generate_204: answered'));
      expect(r.details, contains('stderr (last 40 lines)'));
    });

    test('classifies: bot check, 429, other yt-dlp errors, parse errors, no bridge, engine init', () async {
      Future<DiscoverRefresh> runWith(_FakeBridge b) async {
        now = now.add(const Duration(minutes: 5));
        return service(b).refresh([q1], manual: true);
      }

      var r = await runWith(
        _FakeBridge(
          runs: {
            'quick paneer recipe': [_fail("ERROR: [youtube] Sign in to confirm you're not a bot")],
          },
        ),
      );
      expect(r.status, DiscoverStatus.blocked);
      r = await runWith(
        _FakeBridge(
          runs: {
            'quick paneer recipe': [_fail('ERROR: HTTP Error 429: Too Many Requests')],
          },
        ),
      );
      expect(r.status, DiscoverStatus.blocked);
      // Only the ERROR line is classified: a "timed out" warning elsewhere in stderr isn't offline.
      r = await runWith(
        _FakeBridge(
          runs: {
            'quick paneer recipe': [_fail('WARNING: Retrying: Read timed out\nERROR: Unsupported url scheme')],
          },
        ),
      );
      expect(r.status, DiscoverStatus.ytdlp);
      expect(r.message, 'Unsupported url scheme');
      r = await runWith(
        _FakeBridge(
          runs: {
            'quick paneer recipe': [const SearchRun(ok: true, out: 'Traceback (most recent call last):\n  oops')],
          },
        ),
      );
      expect(r.status, DiscoverStatus.parse);
      r = await runWith(
        _FakeBridge(
          runs: {
            'quick paneer recipe': [MissingPluginException()],
          },
        ),
      );
      expect(r.status, DiscoverStatus.noEngine);
      r = await runWith(_FakeBridge(ready: false, initError: const VideoEngineInitError('failed to initialize')));
      expect(r.status, DiscoverStatus.engineInit);
      expect(r.message, 'failed to initialize');
    });

    test('one failing search does not stop the others', () async {
      final bridge = _FakeBridge(
        runs: {
          'quick paneer recipe': [_fail('ERROR: something odd')],
          'poha recipe': [
            _ok([_entry('ccccccccccc', 'Poha recipe')]),
          ],
        },
      );
      final r = await service(bridge).refresh([q1, q2]);
      expect(r.status, DiscoverStatus.ok);
      expect(_ids(r.cache.videos), ['ccccccccccc']);
      expect(r.cache.queries.single.text, 'poha recipe');
    });

    test('rate limits: 5 searches per refresh, a minute apart, 6 a day; failures never count', () async {
      final ok = _FakeBridge();
      final s = service(ok);
      final many = [for (var i = 0; i < 8; i++) DiscoverQuery(text: 'q$i', term: 't$i', why: '')];
      expect((await s.refresh(many)).status, DiscoverStatus.ok);
      expect(ok.searched.length, maxDiscoverQueries);
      expect((await s.refresh([q1], manual: true)).status, DiscoverStatus.rateLimited);
      for (var i = 0; i < DiscoverService.maxPerDay - 1; i++) {
        now = now.add(const Duration(minutes: 2));
        expect((await s.refresh([q1])).status, DiscoverStatus.ok, reason: 'refresh ${i + 2}');
      }
      now = now.add(const Duration(minutes: 2));
      expect((await s.refresh([q1])).status, DiscoverStatus.rateLimited);
      now = now.add(const Duration(days: 1));
      expect((await s.refresh([q1])).status, DiscoverStatus.ok);
    });

    test('a failed refresh does not count, and a manual pull after it always runs', () async {
      final failing = _FakeBridge(
        runs: {
          'quick paneer recipe': [_fail('ERROR: something odd')],
        },
      );
      final s = service(failing);
      for (var i = 0; i < DiscoverService.maxPerDay + 2; i++) {
        final r = await s.refresh([q1], manual: true); // back to back, no gap
        expect(r.status, DiscoverStatus.ytdlp, reason: 'pull ${i + 1}');
      }
      expect((await s.load()).attempts, isEmpty);
      expect((await s.load()).lastFailed, isTrue);
      // Right after a success, a pull waits for the minute gap again.
      final ok = _FakeBridge();
      final s2 = service(ok);
      expect((await s2.refresh([q1], manual: true)).status, DiscoverStatus.ok);
      expect((await s2.load()).lastFailed, isFalse);
      expect((await s2.refresh([q1], manual: true)).status, DiscoverStatus.rateLimited);
    });

    test('failures keep the cached results', () async {
      await service(
        _FakeBridge(
          runs: {
            'poha recipe': [
              _ok([_entry('ccccccccccc', 'Poha recipe')]),
            ],
          },
        ),
      ).refresh([q2]);
      now = now.add(const Duration(days: 1));
      final r = await service(
        _FakeBridge(
          runs: {
            'quick paneer recipe': [_fail('ERROR: x')],
          },
        ),
      ).refresh([q1]);
      expect(r.status, DiscoverStatus.ytdlp);
      expect(_ids(r.cache.videos), ['ccccccccccc']);
    });

    test('engine freshness: over 30 days old updates first (auto on), or is flagged (auto off)', () async {
      // 2026.11.12 is 39 days old on 2026-12-21.
      var bridge = _FakeBridge(ytdlpVersion: '2026.11.12');
      var stages = <String>[];
      var r = await service(bridge).refresh([q1], onStage: stages.add);
      expect(bridge.calls, ['isReady', 'ensureReady', 'version', 'ensureReady', 'update', 'search']);
      expect(stages, ['Updating video engine…', 'Searching YouTube…']);
      expect(r.details, contains('updated to 2026.12.20'));
      expect(r.needsEngineUpdate, isFalse);

      now = now.add(const Duration(days: 1));
      await prefs.setBool('video_auto_update', false);
      bridge = _FakeBridge(ytdlpVersion: '2026.11.12');
      r = await service(bridge).refresh([q1]);
      expect(bridge.calls, isNot(contains('update')));
      expect(r.needsEngineUpdate, isTrue);
      expect(r.status, DiscoverStatus.ok); // still searched

      // Fresh engine, weekly check not due: no update.
      now = now.add(const Duration(days: 1));
      await prefs.setBool('video_auto_update', true);
      await prefs.setInt('video_last_update_check', now.millisecondsSinceEpoch);
      bridge = _FakeBridge(ytdlpVersion: '2026.12.12');
      await service(bridge).refresh([q1]);
      expect(bridge.calls, isNot(contains('update')));
    });

    test('engine is checked once per session', () async {
      final bridge = _FakeBridge(ytdlpVersion: '2026.12.12');
      final s = service(bridge);
      await s.refresh([q1]);
      now = now.add(const Duration(minutes: 5));
      await s.refresh([q1], manual: true);
      expect(bridge.calls.where((c) => c == 'version').length, 1);
    });

    test('diagnose: one search, full details, nothing cached, no rate limit', () async {
      final bridge = _FakeBridge(
        runs: {
          'paneer recipe': [
            _ok([_entry('ccccccccccc', 'Paneer recipe')]),
          ],
        },
      );
      final s = service(bridge);
      for (var i = 0; i < 3; i++) {
        final r = await s.diagnose();
        expect(r.status, DiscoverStatus.ok);
        expect(r.cache.videos.length, 1);
        expect(r.details, contains('Entry point: Settings > Diagnostics'));
        expect(r.details, contains('yt-dlp 2026.12.12'));
      }
      expect(bridge.calls.where((c) => c == 'version').length, 3); // engine always checked
      expect(File('${dir.path}/cache.json').existsSync(), isFalse);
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
      expect(await thumbs.get(_v('aaaaaaaaaaa')), isNotNull);
      expect(fetched.single.toString(), 'https://i.ytimg.com/vi/aaaaaaaaaaa/mqdefault.jpg');
      await thumbs.get(_v('aaaaaaaaaaa'));
      expect(fetched.length, 1); // from disk

      size = ThumbnailCache.maxBytes + 1;
      expect(await thumbs.get(_v('bbbbbbbbbbb')), isNull);
      expect(File('${dir.path}/thumbs/bbbbbbbbbbb.jpg').existsSync(), isFalse);

      final bridge = _FakeBridge(
        runs: {
          'poha recipe': [
            _ok([_entry('ccccccccccc', 'Poha recipe')]),
          ],
        },
      );
      await service(bridge, thumbs: thumbs).refresh([q2]);
      expect(File('${dir.path}/thumbs/aaaaaaaaaaa.jpg').existsSync(), isFalse);
    });

    test('cancel stops the running search and changes nothing', () async {
      final bridge = _FakeBridge(
        runs: {
          'quick paneer recipe': [const VideoBridgeCancelled()],
        },
      );
      final r = await service(bridge).refresh([q1, q2]);
      expect(r.status, DiscoverStatus.cancelled);
      expect(bridge.searched.length, 1);
      expect((await service(bridge).load()).lastFailed, isFalse);
    });
  });
}
