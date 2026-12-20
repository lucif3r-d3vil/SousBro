import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/import/import_result.dart';
import 'package:sousbro/import/import_service.dart';
import 'package:sousbro/import/llm/client.dart';
import 'package:sousbro/import/llm/gemini.dart';
import 'package:sousbro/import/llm/prompts.dart';
import 'package:sousbro/import/share_url.dart';
import 'package:sousbro/import/video/video_bridge.dart';
import 'package:sousbro/import/video/video_engine.dart';
import 'package:sousbro/import/video/video_importer.dart';
import 'package:sousbro/import/video/ytdlp_errors.dart';
import 'package:sousbro/import/web.dart';
import 'package:sousbro/settings/ai_settings.dart';

import 'helpers/fake_http.dart';

const gemini = AiConfig(baseUrl: 'https://g.example', model: 'gemini-x', apiKey: 'k', provider: AiProvider.gemini);
const openRouter = AiConfig(baseUrl: 'https://or.example', model: 'm', apiKey: 'k', provider: AiProvider.openRouter);

const ytShort = 'https://www.youtube.com/shorts/abcDEF12345';
const igReel = 'https://www.instagram.com/reel/C0dEreel/';

Map<String, Object?> info(String name, [Map<String, Object?> changes = const {}]) => {
  ...jsonDecode(fixture('video/$name')) as Map<String, Object?>,
  ...changes,
};

final draftJson = jsonEncode({
  'title': 'Dal Tadka',
  'ingredient_groups': [
    {
      'name': null,
      'items': ['1 katori toor dal', '2-3 green chillies'],
    },
  ],
  'steps': ['Cook the dal.', 'Temper and serve.'],
  'author': 'someone the model made up',
});

class FakeBridge implements VideoBridge {
  FakeBridge({this.meta, this.infoError, this.audioPath, this.downloadError});
  Map<String, Object?>? meta;
  String? infoError;
  String? audioPath;
  String? downloadError;
  bool ready = true;
  final calls = <String>[];
  final cancelled = <String>[];
  final cleaned = <String>[];

  @override
  Future<bool> isReady() async => ready;
  @override
  Future<String?> ensureReady() async {
    calls.add('ensureReady');
    ready = true;
    return '2026.12.01';
  }

  @override
  Future<Map<String, Object?>> getInfo(String url, {required String processId}) async {
    calls.add('getInfo');
    if (infoError != null) throw VideoBridgeError('ERROR: $infoError');
    return meta!;
  }

  @override
  Future<String> downloadAudio(String url, {required String processId, required int maxBytes}) async {
    calls.add('downloadAudio');
    if (downloadError != null) throw VideoBridgeError('ERROR: $downloadError');
    return audioPath!;
  }

  @override
  Future<void> cancel(String processId) async => cancelled.add(processId);
  @override
  Future<void> cleanup(String processId) async => cleaned.add(processId);
  @override
  Future<String?> version() async => '2026.12.01';
  @override
  Future<({bool updated, String? version})> update({String channel = 'stable'}) async {
    calls.add('update');
    return (updated: true, version: '2026.12.20');
  }
}

/// Records what it was asked. [replies] are served in order; an LlmError entry is thrown.
class FakeChat implements ChatJsonClient {
  FakeChat(this.replies, {this.media});
  final List<Object> replies;
  final GeminiMedia? media;
  final requests = <List<Map<String, String>>>[];

  @override
  Future<String> chatJson(List<Map<String, String>> messages, {CancelToken? cancelToken}) async {
    requests.add(messages);
    final r = replies[requests.length - 1];
    if (r is LlmError) throw r;
    return r as String;
  }
}

class MockFiles extends Mock implements GeminiFiles {}

class Harness {
  Harness(this.bridge, {List<Object>? text, List<Object>? media, MockFiles? files, Dio? dio})
    : textReplies = text ?? [draftJson],
      mediaReplies = media ?? [draftJson],
      files = files ?? MockFiles() {
    importer = VideoImporter(
      bridge: bridge,
      dio: dio,
      textClient: (_) {
        final c = FakeChat(textReplies);
        textChats.add(c);
        return c;
      },
      mediaClient: (_, m) {
        mediaChats.add(FakeChat(mediaReplies.sublist(mediaChats.length), media: m));
        return mediaChats.last;
      },
      files: (_) => this.files,
    );
  }

  final FakeBridge bridge;
  final List<Object> textReplies;
  final List<Object> mediaReplies;
  final MockFiles files;
  final textChats = <FakeChat>[];
  final mediaChats = <FakeChat>[];
  final stages = <String>[];
  late final VideoImporter importer;

  Future<ImportResult> run(String url, AiConfig? ai, {CancelToken? cancelToken}) =>
      importer.importUrl(url, detectVideoPlatform(url)!, ai: ai, cancelToken: cancelToken, onStage: stages.add);
}

Future<String> tempAudio(Directory dir, int bytes, {String ext = 'm4a'}) async {
  final f = File('${dir.path}/audio.$ext');
  final raf = await f.open(mode: FileMode.write);
  await raf.truncate(bytes);
  await raf.close();
  return f.path;
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('sousbro-video-test-'));
  tearDown(() => tmp.deleteSync(recursive: true));
  setUpAll(() => registerFallbackValue(CancelToken()));

  group('caption heuristic (ported)', () {
    test('original Python cases', () {
      expect(captionHasIngredients(info('ytdlp_youtube_short_caption.json')['description'] as String), isTrue);
      expect(captionHasIngredients(info('ytdlp_instagram_reel_short_caption.json')['description'] as String), isFalse);
      expect(captionHasIngredients('2 days ago I made this\nso good\n#dal'), isFalse);
      expect(captionHasIngredients('2 cups rice\n1 tbsp ghee\npinch of salt'), isTrue);
    });
  });

  group('youtubeWatchUrl', () {
    for (final (url, want) in [
      ('https://youtu.be/abcDEF12345?si=x', 'https://www.youtube.com/watch?v=abcDEF12345'),
      ('https://www.youtube.com/shorts/abcDEF12345', 'https://www.youtube.com/watch?v=abcDEF12345'),
      ('https://m.youtube.com/watch?v=abcDEF12345&t=3', 'https://www.youtube.com/watch?v=abcDEF12345'),
      ('https://www.youtube.com/live/abcDEF12345', 'https://www.youtube.com/watch?v=abcDEF12345'),
      ('https://www.youtube.com/embed/abcDEF12345', 'https://www.youtube.com/watch?v=abcDEF12345'),
      ('https://www.youtube.com/watch?v=short', null),
      ('https://www.instagram.com/reel/C0dEreel/', null),
    ]) {
      test(url, () => expect(youtubeWatchUrl(url), want));
    }
  });

  group('yt-dlp error classifier (ported)', () {
    for (final (msg, kind) in [
      ("[Instagram] DSx1abcDEF: This content isn't available to everyone: It can't be seen by certain audiences.", Restriction.audience),
      (
        '[Instagram] C0dEreel: Requested content is not available, rate-limit reached or login required. '
            'Use --cookies, --cookies-from-browser, --username and --password',
        Restriction.login,
      ),
      ('[Instagram] C0dEreel: Main webpage is locked behind the login page.', Restriction.login),
      ('[instagram:user] demo.kitchen: This account is private', Restriction.private),
      ("[youtube] abcDEF12345: Private video. Sign in if you've been granted access", Restriction.private),
      (
        '[youtube] abcDEF12345: Sign in to confirm your age. This video may be inappropriate for some users.',
        Restriction.age,
      ),
      ('[TikTok] 7312345678901234567: This video is age-restricted', Restriction.age),
      ('[Instagram] C0dEreel: rate-limit reached', Restriction.rateLimit),
      ('[TikTok] 7312345678901234567: HTTP Error 429: Too Many Requests', Restriction.rateLimit),
    ]) {
      test('restricted ($kind): $msg', () {
        final k = classifyYtdlpError(msg);
        expect(k, isA<YtdlpRestricted>());
        expect((k as YtdlpRestricted).restriction, kind);
      });
    }
    for (final msg in [
      '[youtube] abcDEF12345: Unable to download webpage: <urlopen error timed out>',
      '[Instagram] C0dEreel: Unable to download API page: [Errno -3] Temporary failure in name resolution',
      '[TikTok] 731: Unable to download webpage: HTTP Error 503: Service Unavailable',
      '[youtube] abcDEF12345: Unable to download webpage: [Errno 7] No address associated with hostname',
    ]) {
      test('network: $msg', () => expect(classifyYtdlpError(msg), isA<YtdlpNetwork>()));
    }
    for (final msg in [
      '[youtube] abcDEF12345: Video unavailable. This video has been removed by the uploader',
      '[Instagram] C0dEreel: Unable to extract shared data; please report this issue',
      'Unsupported URL: https://www.instagram.com/stories/x/',
    ]) {
      test('other: $msg', () => expect(classifyYtdlpError(msg), isA<YtdlpOther>()));
    }
    test('cleans stderr: last ERROR line, no colours, no prefix', () {
      expect(
        cleanYtdlpMessage('WARNING: x\n\x1b[0;31mERROR:\x1b[0m [youtube] abc: Private video'),
        '[youtube] abc: Private video',
      );
    });
  });

  group('import paths', () {
    test('no key: needs_ai_key before any video work', () async {
      final h = Harness(FakeBridge());
      final r = await h.run(ytShort, null);
      expect(r, isA<ResultNeedsAiKey>().having((r) => r.video, 'video', isTrue));
      expect(h.bridge.calls, isEmpty);
    });

    test('caption with ingredients: caption only, no download, attribution kept', () async {
      final h = Harness(FakeBridge(meta: info('ytdlp_youtube_short_caption.json')));
      final r = await h.run('https://youtube.com/shorts/abcDEF12345?si=track', gemini) as ResultOk;
      expect(h.bridge.calls, isNot(contains('downloadAudio')));
      expect(h.mediaChats, isEmpty);
      final user = h.textChats.single.requests.single[1]['content']!;
      expect(user, contains('1 katori toor dal'));
      expect(h.textChats.single.requests.single[0]['content'], videoSystemPrompt);
      final recipe = r.recipe;
      expect(recipe.extractionMethod, 'video');
      expect(recipe.sourcePlatform, 'youtube');
      expect(recipe.sourceAuthor, '@testkitchendemo'); // from yt-dlp, not the model
      expect(recipe.imageUrl, 'https://i.ytimg.com/vi/abcDEF12345/hqdefault.jpg');
      expect(recipe.sourceUrl, ytShort);
      expect(recipe.ingredientGroups.single.items.last.quantityMax, 3); // parsed by ingredients.dart
      expect(h.bridge.cleaned, hasLength(1));
    });

    test('YouTube on Gemini: Gemini reads the URL, nothing downloaded', () async {
      final h = Harness(FakeBridge(meta: info('ytdlp_youtube_short_caption.json', {'description': 'So good!'})));
      final r = await h.run(ytShort, gemini);
      expect(r, isA<ResultOk>());
      expect(h.bridge.calls, isNot(contains('downloadAudio')));
      final media = h.mediaChats.single.media as YoutubeMedia;
      expect(media.watchUrl, 'https://www.youtube.com/watch?v=abcDEF12345');
      expect(h.stages, contains('Gemini is watching the video'));
    });

    test('YouTube URL refused (e.g. unlisted): falls back to the audio', () async {
      final bridge = FakeBridge(meta: info('ytdlp_youtube_short_caption.json', {'description': ''}));
      bridge.audioPath = await tempAudio(tmp, 1000);
      final h = Harness(bridge, media: [const LlmError('LLM HTTP 400: bad uri', statusCode: 400), draftJson]);
      expect(await h.run(ytShort, gemini), isA<ResultOk>());
      expect(h.mediaChats.map((c) => c.media.runtimeType), [YoutubeMedia, InlineMedia]);
    });

    test('YouTube URL hits the quota: no audio retry, AI error', () async {
      final h = Harness(
        FakeBridge(meta: info('ytdlp_youtube_short_caption.json', {'description': ''})),
        media: [const LlmError('rate limit or quota reached (HTTP 429): x', statusCode: 429)],
      );
      final r = await h.run(ytShort, gemini);
      expect(r, isA<ResultFailed>().having((r) => r.reason, 'reason', FailReason.aiError));
      expect(h.bridge.calls, isNot(contains('downloadAudio')));
    });

    test('YouTube metadata broken: oEmbed fills title/author/thumbnail, Gemini reads the URL', () async {
      final oembed = FakeAdapter({
        'https://www.youtube.com/oembed?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3DabcDEF12345&format=json':
            html(
              jsonEncode({
                'title': 'Dal Tadka',
                'author_name': 'Test Kitchen Demo',
                'author_url': 'https://www.youtube.com/@testkitchendemo',
                'thumbnail_url': 'https://i.ytimg.com/vi/abcDEF12345/hqdefault.jpg',
              }),
            ),
      });
      final h = Harness(
        FakeBridge(infoError: '[youtube] abcDEF12345: Failed to extract any player response; please report this issue'),
        dio: fakeDio(oembed),
      );
      final r = await h.run(ytShort, gemini) as ResultOk;
      expect(h.mediaChats.single.media, isA<YoutubeMedia>());
      expect(r.recipe.sourceAuthor, '@testkitchendemo');
      expect(r.recipe.imageUrl, 'https://i.ytimg.com/vi/abcDEF12345/hqdefault.jpg');
      expect(h.mediaChats.single.requests.single[1]['content'], contains('Video title: Dal Tadka'));
    });

    test('metadata broken and not Gemini: video unavailable', () async {
      final h = Harness(FakeBridge(infoError: '[youtube] abc: Failed to extract any player response'));
      final r = await h.run(ytShort, openRouter);
      expect(r, isA<ResultFailed>().having((r) => r.reason, 'reason', FailReason.videoUnavailable));
    });

    test('network error: site unreachable', () async {
      final h = Harness(FakeBridge(infoError: '[Instagram] C0dEreel: Unable to download webpage: <urlopen error timed out>'));
      final r = await h.run(igReel, gemini);
      expect(r, isA<ResultFailed>().having((r) => r.reason, 'reason', FailReason.unreachable));
    });

    test('Instagram reel on Gemini: small audio goes inline with the caption', () async {
      final bridge = FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json'));
      bridge.audioPath = await tempAudio(tmp, 2000);
      final h = Harness(bridge);
      final r = await h.run(igReel, gemini) as ResultOk;
      final media = h.mediaChats.single.media as InlineMedia;
      expect((media.mimeType, media.bytes.length), ('audio/m4a', 2000));
      expect(h.mediaChats.single.requests.single[1]['content'], contains('One-pot dal tonight'));
      expect(r.recipe.sourceAuthor, 'demo.kitchen'); // channel, since uploader_id isn't a handle
      expect(r.recipe.sourcePlatform, 'instagram');
      expect(h.bridge.cleaned, hasLength(1));
      verifyNever(() => h.files.upload(any(), any(), cancelToken: any(named: 'cancelToken')));
    });

    test('audio over 14 MB: Files API upload, deleted after extraction', () async {
      final bridge = FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json'));
      bridge.audioPath = await tempAudio(tmp, maxInlineAudioBytes + 1, ext: 'webm');
      final files = MockFiles();
      when(
        () => files.upload(any(), any(), cancelToken: any(named: 'cancelToken')),
      ).thenAnswer((_) async => (name: 'files/abc', uri: 'https://g.example/files/abc'));
      when(() => files.delete(any())).thenAnswer((_) async {});
      final h = Harness(bridge, files: files);
      expect(await h.run(igReel, gemini), isA<ResultOk>());
      final media = h.mediaChats.single.media as FileMedia;
      expect((media.uri, media.mimeType), ('https://g.example/files/abc', 'audio/webm'));
      verify(() => files.upload(bridge.audioPath!, 'audio/webm', cancelToken: any(named: 'cancelToken'))).called(1);
      verify(() => files.delete('files/abc')).called(1);
    });

    test('Files API file is deleted even when extraction fails', () async {
      final bridge = FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json'));
      bridge.audioPath = await tempAudio(tmp, maxInlineAudioBytes + 1);
      final files = MockFiles();
      when(
        () => files.upload(any(), any(), cancelToken: any(named: 'cancelToken')),
      ).thenAnswer((_) async => (name: 'files/abc', uri: 'u'));
      when(() => files.delete(any())).thenAnswer((_) async {});
      final h = Harness(bridge, files: files, media: [const LlmError('boom'), const LlmError('boom')]);
      expect(await h.run(igReel, gemini), isA<ResultFailed>());
      verify(() => files.delete('files/abc')).called(1);
    });

    test('too long and the caption has no ingredients: refused before download or AI', () async {
      final h = Harness(FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json', {'duration': 20 * 60})));
      final r = await h.run(igReel, gemini);
      expect(r, isA<ResultFailed>().having((r) => r.reason, 'reason', FailReason.videoTooLong));
      expect(h.bridge.calls, isNot(contains('downloadAudio')));
      expect([...h.textChats, ...h.mediaChats], isEmpty);
    });

    test('long video whose caption lists ingredients still imports', () async {
      final h = Harness(FakeBridge(meta: info('ytdlp_youtube_short_caption.json', {'duration': 3600})));
      expect(await h.run(ytShort, gemini), isA<ResultOk>());
    });

    test('Instagram login wall: blocked, "Instagram login coming soon"', () async {
      final h = Harness(FakeBridge(infoError: '[Instagram] C0dEreel: Main webpage is locked behind the login page.'));
      final r = await h.run(igReel, gemini) as ResultBlocked;
      expect(r.message, 'Instagram requires a login to see this video. Instagram login is coming soon.');
      expect(r.reason, startsWith('login: '));
    });

    test('YouTube age restriction: blocked, honest message', () async {
      final h = Harness(FakeBridge(infoError: '[youtube] abcDEF12345: Sign in to confirm your age.'));
      final r = await h.run(ytShort, gemini) as ResultBlocked;
      expect(r.message, "This YouTube video is age-restricted. SousBro doesn't try to get around that.");
    });

    test('restriction during the audio download is blocked too', () async {
      final h = Harness(
        FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json'), downloadError: '[Instagram] x: Private video'),
      );
      expect(await h.run(igReel, gemini), isA<ResultBlocked>());
    });

    test('audio download fails: caption alone is tried', () async {
      final h = Harness(
        FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json'), downloadError: 'Unable to extract video url'),
      );
      expect(await h.run(igReel, gemini), isA<ResultOk>());
      expect(h.textChats, hasLength(1));
      expect(h.mediaChats, isEmpty);
    });

    test('non-Gemini provider: caption only, never downloads', () async {
      final h = Harness(FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json')));
      expect(await h.run(igReel, openRouter), isA<ResultOk>());
      expect(h.bridge.calls, isNot(contains('downloadAudio')));
      expect(h.textChats.single.requests.single[1]['content'], contains('One-pot dal tonight'));
    });

    test('non-Gemini provider, caption has no recipe: says audio needs Gemini', () async {
      final h = Harness(
        FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json')),
        text: ['{"error": "no_recipe"}'],
      );
      final r = await h.run(igReel, openRouter);
      expect(r, isA<ResultFailed>().having((r) => r.reason, 'reason', FailReason.videoNeedsGemini));
    });

    test('non-Gemini provider, no caption: needs Gemini without calling the LLM', () async {
      final h = Harness(FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json', {'description': ''})));
      final r = await h.run(igReel, openRouter);
      expect(r, isA<ResultFailed>().having((r) => r.reason, 'reason', FailReason.videoNeedsGemini));
      expect(h.textChats, isEmpty);
    });

    test('first use shows the preparing stage', () async {
      final h = Harness(FakeBridge(meta: info('ytdlp_youtube_short_caption.json'))..ready = false);
      await h.run(ytShort, gemini);
      expect(h.stages.first, 'preparing the video engine (first time only)');
    });

    test('cancel stops the yt-dlp process of this import', () async {
      final h = Harness(FakeBridge(meta: info('ytdlp_youtube_short_caption.json')));
      final token = CancelToken();
      final future = h.run(ytShort, gemini, cancelToken: token);
      token.cancel();
      await future;
      await Future<void>.delayed(Duration.zero);
      expect(h.bridge.cancelled, hasLength(1));
      expect(h.bridge.cancelled.single, h.bridge.cleaned.single);
    });
  });

  group('engine auto-update', () {
    Future<(VideoEngine, FakeBridge, VideoEngineSettings)> engine(Map<String, Object> prefs, DateTime now) async {
      SharedPreferences.setMockInitialValues(prefs);
      final settings = VideoEngineSettings(await SharedPreferences.getInstance());
      final bridge = FakeBridge();
      return (VideoEngine(bridge, settings, now: () => now), bridge, settings);
    }

    final now = DateTime.utc(2026, 12, 20);
    test('on by default (non-F-Droid build), first check runs and is remembered', () async {
      final (e, bridge, settings) = await engine({}, now);
      expect(settings.autoUpdate, isTrue);
      final stages = <String>[];
      await e.maybeAutoUpdate(stages.add);
      expect(bridge.calls, ['update']);
      expect(stages, ['checking for video engine updates']);
      expect(settings.lastCheck, now);
    });

    test('checked less than a week ago: skipped', () async {
      final last = now.subtract(const Duration(days: 6)).millisecondsSinceEpoch;
      final (e, bridge, _) = await engine({'video_last_update_check': last}, now);
      await e.maybeAutoUpdate((_) {});
      expect(bridge.calls, isEmpty);
    });

    test('toggle off: never checks', () async {
      final (e, bridge, _) = await engine({'video_auto_update': false}, now);
      await e.maybeAutoUpdate((_) {});
      expect(bridge.calls, isEmpty);
    });

    test('the importer runs the weekly check', () async {
      final (e, bridge, _) = await engine({}, now);
      bridge.meta = info('ytdlp_youtube_short_caption.json');
      final importer = VideoImporter(bridge: bridge, engine: e, textClient: (_) => FakeChat([draftJson]));
      await importer.importUrl(ytShort, VideoPlatform.youtube, ai: gemini);
      expect(bridge.calls, containsAllInOrder(['ensureReady', 'update', 'getInfo']));
    });
  });

  group('ImportService routing', () {
    ImportService svc(VideoImporter? video, AiConfig? ai, FakeAdapter web) =>
        ImportService(web: WebImporter(dio: fakeDio(web)), loadAi: () async => ai, video: video);

    test('video links go to the video importer, never the web importer', () async {
      final web = FakeAdapter();
      final h = Harness(FakeBridge(meta: info('ytdlp_youtube_short_caption.json')));
      final all = await svc(h.importer, gemini, web).start('https://youtu.be/abcDEF12345?si=x').states.toList();
      expect(all.last, isA<ImportSucceeded>());
      expect(web.requests, isEmpty);
    });

    test('no video engine (non-Android): fails cleanly', () async {
      final all = await svc(null, gemini, FakeAdapter()).start(igReel).states.toList();
      expect((all.last as ImportFailed).kind, ImportFailure.videoUnavailable);
    });

    test('no key: the video needs-key message', () async {
      final all = await svc(Harness(FakeBridge()).importer, null, FakeAdapter()).start(igReel).states.toList();
      final last = all.last as ImportFailed;
      expect((last.kind, last.message), (ImportFailure.needsAiKey, videoNeedsAiKeyMessage));
    });

    test('blocked videos show the importer message', () async {
      final h = Harness(FakeBridge(infoError: '[Instagram] C0dEreel: login required'));
      final all = await svc(h.importer, gemini, FakeAdapter()).start(igReel).states.toList();
      final last = all.last as ImportFailed;
      expect(last.kind, ImportFailure.blocked);
      expect(last.message, contains('Instagram login is coming soon'));
    });
  });
}
