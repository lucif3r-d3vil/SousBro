import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/import/import_result.dart';
import 'package:sousbro/import/import_service.dart';
import 'package:sousbro/import/llm/ai_chain.dart';
import 'package:sousbro/import/llm/client.dart';
import 'package:sousbro/import/llm/gemini.dart';
import 'package:sousbro/import/llm/prompts.dart';
import 'package:sousbro/import/llm/retry.dart';
import 'package:sousbro/import/llm/trace.dart';
import 'package:sousbro/import/ocr/ocr.dart';
import 'package:sousbro/import/share_url.dart';
import 'package:sousbro/import/video/video_bridge.dart';
import 'package:sousbro/import/video/video_engine.dart';
import 'package:sousbro/import/video/video_importer.dart';
import 'package:sousbro/import/video/ytdlp_errors.dart';
import 'package:sousbro/import/web.dart';
import 'package:sousbro/settings/ai_settings.dart';

import 'helpers/fake_http.dart';

const gemini = AiConfig(baseUrl: 'https://g.example', model: 'gemini-x', apiKey: 'k', provider: AiProvider.gemini);
const custom = AiConfig(baseUrl: 'https://c.example', model: 'c', apiKey: 'k', provider: AiProvider.custom);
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

/// yt-dlp formats as Instagram (DASH: separate video and audio) and TikTok (muxed only) list them.
const dashFormats = [
  {'format_id': 'v240', 'vcodec': 'avc1.4d401e', 'acodec': 'none', 'height': 426},
  {'format_id': 'v720', 'vcodec': 'avc1.64001f', 'acodec': 'none', 'height': 1280},
  {'format_id': 'a', 'vcodec': 'none', 'acodec': 'mp4a.40.2'},
];
const muxedFormats = [
  {'format_id': 'h264_540p', 'vcodec': 'h264', 'acodec': 'aac', 'height': 1024},
];

class FakeBridge implements VideoBridge {
  FakeBridge({this.meta, this.infoError, Map<String, String>? files, Map<String, String>? downloadErrors})
    : files = files ?? {},
      downloadErrors = downloadErrors ?? {};
  Map<String, Object?>? meta;
  String? infoError;

  /// Download name ("video" / "audio") -> the file it produces, or the yt-dlp error it fails with.
  final Map<String, String> files;
  final Map<String, String> downloadErrors;
  final downloads = <({String name, String format, String sort})>[];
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
  Future<String> download(
    String url, {
    required String processId,
    required String name,
    required String format,
    required String sort,
    required int maxBytes,
  }) async {
    calls.add('download');
    downloads.add((name: name, format: format, sort: sort));
    if (downloadErrors[name] case final err?) throw VideoBridgeError('ERROR: $err');
    final path = files[name];
    if (path == null) throw const VideoBridgeError('ERROR: download produced no file');
    return path;
  }

  /// What probeDuration returns (null: unknown), and kept files per "importId/name".
  double? probed;
  final retained = <String, String>{};
  final retainCalls = <String>[];
  OcrFrames? ocr;

  @override
  Future<double?> probeDuration(String path) async {
    calls.add('probe');
    return probed;
  }

  @override
  Future<String> sha256(String path) async => 'sha';
  @override
  Future<SearchRun> search(
    String query, {
    required int limit,
    required String processId,
    int socketTimeoutSec = 20,
    Duration overallTimeout = const Duration(seconds: 90),
  }) async => const SearchRun(ok: true);
  @override
  Future<void> retain(String processId, String importId) async => retainCalls.add(importId);
  @override
  Future<String?> findRetained(String importId, String name) async => retained['$importId/$name'];
  @override
  Future<void> purgeRetained(Duration maxAge) async {}
  @override
  Future<void> discardRetained(String importId) async {}
  @override
  Future<OcrFrames> ocrFrames(
    String path, {
    required String processId,
    required String dataPath,
    required String languages,
    required Map<String, String> hashes,
    int maxFrames = 60,
    double fps = 1,
  }) async => ocr ?? const OcrFrames(frames: 0, kept: 0, texts: []);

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
  FakeChat(this.replies, {this.media = const [], this.resolution, this.trace});
  final List<Object> replies;
  final List<GeminiMedia> media;
  final MediaResolution? resolution;
  final AiTrace? trace;
  final requests = <List<Map<String, String>>>[];

  @override
  Future<String> chatJson(List<Map<String, String>> messages, {CancelToken? cancelToken}) async {
    requests.add(messages);
    trace?.add('generate POST stub, try ${requests.length}'); // as the real client does, before the call
    final r = replies[requests.length - 1];
    if (r is LlmError) throw r;
    return r as String;
  }
}

class MockFiles extends Mock implements GeminiFiles {}

class Harness {
  Harness(
    this.bridge, {
    List<Object>? text,
    List<Object>? media,
    MockFiles? files,
    Dio? dio,
    this.ocr,
    OpenRouterVideoFactory? openRouterVideo,
  }) : textReplies = text ?? [draftJson],
       mediaReplies = media ?? [draftJson],
       files = files ?? MockFiles() {
    importer = VideoImporter(
      bridge: bridge,
      dio: dio,
      textClient: (_, trace) {
        final c = FakeChat(textReplies, trace: trace);
        textChats.add(c);
        return c;
      },
      mediaClient: (ai, m, res, trace) {
        mediaModels.add(ai.model);
        mediaChats.add(FakeChat(mediaReplies.sublist(mediaChats.length), media: m, resolution: res, trace: trace));
        return mediaChats.last;
      },
      files: (_, _) => this.files,
      openRouterVideo: openRouterVideo,
      retrier: Retrier(policy: RetryPolicy.once),
      ocr: ocr,
    );
  }

  final FakeBridge bridge;
  final OcrEngine? ocr;
  final List<Object> textReplies;
  final List<Object> mediaReplies;
  final MockFiles files;
  final textChats = <FakeChat>[];
  final mediaChats = <FakeChat>[];
  final mediaModels = <String>[];
  final stages = <String>[];
  late final VideoImporter importer;

  /// The last run's Details header and AI trace.
  ImportLog log = ImportLog(echo: false);

  Future<ImportResult> run(String url, AiConfig? ai, {CancelToken? cancelToken, AiChain? chain, String? importId}) {
    log = ImportLog(
      secrets: [?ai?.apiKey, for (final c in chain?.providers ?? const <AiConfig>[]) c.apiKey],
      echo: false,
    );
    return importer.importUrl(
      url,
      detectVideoPlatform(url)!,
      ai: ai,
      chain: chain,
      importId: importId,
      cancelToken: cancelToken,
      onStage: stages.add,
      log: log,
    );
  }
}

Future<String> tempFile(Directory dir, int bytes, {String name = 'audio', String ext = 'm4a'}) async {
  final f = File('${dir.path}/$name.$ext');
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
      (
        "[Instagram] DSx1abcDEF: This content isn't available to everyone: It can't be seen by certain audiences.",
        Restriction.audience,
      ),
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
      expect(h.bridge.downloads, isEmpty);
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
      expect(h.bridge.downloads, isEmpty);
      final media = h.mediaChats.single.media.single as YoutubeMedia;
      expect(media.watchUrl, 'https://www.youtube.com/watch?v=abcDEF12345');
      expect(h.stages, contains('Gemini is watching the video'));
    });

    test('YouTube URL refused (e.g. unlisted): falls back to a downloaded clip', () async {
      final bridge = FakeBridge(meta: info('ytdlp_youtube_short_caption.json', {'description': ''}));
      bridge.files['video'] = await tempFile(tmp, 1000, name: 'video', ext: 'mp4');
      final h = Harness(bridge, media: [const LlmError('LLM HTTP 400: bad uri', statusCode: 400), draftJson]);
      expect(await h.run(ytShort, gemini), isA<ResultOk>());
      expect(h.mediaChats.map((c) => c.media.single.runtimeType), [YoutubeMedia, InlineMedia]);
      expect(h.mediaChats.first.resolution, MediaResolution.low); // YouTube URL: LOW at 0.2 fps
    });

    test('YouTube URL hits the quota: no audio retry, AI error', () async {
      final h = Harness(
        FakeBridge(meta: info('ytdlp_youtube_short_caption.json', {'description': ''})),
        media: [const LlmError('rate limit or quota reached (HTTP 429): x', statusCode: 429)],
      );
      final r = await h.run(ytShort, gemini);
      expect(r, isA<ResultFailed>().having((r) => r.reason, 'reason', FailReason.aiError));
      expect(h.bridge.downloads, isEmpty);
    });

    test('YouTube metadata broken: oEmbed fills title/author/thumbnail, Gemini reads the URL', () async {
      final oembed = FakeAdapter({
        'https://www.youtube.com/oembed?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3DabcDEF12345&format=json': html(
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
      expect(h.mediaChats.single.media.single, isA<YoutubeMedia>());
      expect(r.recipe.sourceAuthor, '@testkitchendemo');
      expect(r.recipe.imageUrl, 'https://i.ytimg.com/vi/abcDEF12345/hqdefault.jpg');
      expect(h.mediaChats.single.requests.single[1]['content'], contains('Video title: Dal Tadka'));
    });

    test('metadata broken and not Gemini: video unavailable', () async {
      final h = Harness(FakeBridge(infoError: '[youtube] abc: Failed to extract any player response'));
      final r = await h.run(ytShort, custom);
      expect(r, isA<ResultFailed>().having((r) => r.reason, 'reason', FailReason.videoUnavailable));
    });

    test('network error: site unreachable', () async {
      final h = Harness(
        FakeBridge(infoError: '[Instagram] C0dEreel: Unable to download webpage: <urlopen error timed out>'),
      );
      final r = await h.run(igReel, gemini);
      expect(r, isA<ResultFailed>().having((r) => r.reason, 'reason', FailReason.unreachable));
    });

    test('Instagram reel: highest video-only stream <=480p + smallest audio-only, inline, MEDIUM at 1 fps', () async {
      final bridge = FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json', {'formats': dashFormats}));
      bridge.files['video'] = await tempFile(tmp, 3000, name: 'video', ext: 'mp4');
      bridge.files['audio'] = await tempFile(tmp, 2000);
      final h = Harness(bridge);
      final r = await h.run(igReel, gemini) as ResultOk;
      expect(bridge.downloads, [
        (name: 'video', format: 'bv', sort: 'res:480,+size,+br'), // highest <=480p, else smallest above
        (name: 'audio', format: 'ba', sort: '+size,+br,+res'), // smallest
      ]);
      final chat = h.mediaChats.single;
      final parts = chat.media.cast<InlineMedia>();
      expect(
        [for (final p in parts) (p.mimeType, p.bytes.length, p.fps)],
        [('video/mp4', 3000, clipFps), ('audio/m4a', 2000, clipFps)],
      );
      expect(chat.resolution, MediaResolution.medium); // fixture reel is under 3 minutes
      final user = chat.requests.single[1]['content']!;
      expect(user, contains('One-pot dal tonight'));
      expect(user, contains('silent video plus its sound as a separate audio file'));
      expect(r.recipe.sourceAuthor, 'demo.kitchen'); // channel, since uploader_id isn't a handle
      expect(r.recipe.sourcePlatform, 'instagram');
      expect(h.bridge.cleaned, hasLength(1));
      verifyNever(() => h.files.upload(any(), any(), cancelToken: any(named: 'cancelToken')));
    });

    test('music only, recipe as text on screen, no caption: Gemini reads the frames', () async {
      final bridge = FakeBridge(
        meta: info('ytdlp_instagram_reel_short_caption.json', {
          'description': '',
          'duration': 42,
          'formats': dashFormats,
        }),
      );
      bridge.files['video'] = await tempFile(tmp, 4000, name: 'video', ext: 'mp4');
      bridge.files['audio'] = await tempFile(tmp, 900); // just the music
      final h = Harness(bridge);
      final r = await h.run(igReel, gemini) as ResultOk;
      expect(h.textChats, isEmpty, reason: 'no caption-only attempt');
      final chat = h.mediaChats.single;
      expect(chat.media.first, isA<InlineMedia>().having((m) => m.mimeType, 'mime', 'video/mp4'));
      expect((chat.media.first as InlineMedia).fps, 1.0);
      expect(chat.resolution, MediaResolution.medium);
      final system = chat.requests.single[0]['content']!;
      expect(system, videoSystemPrompt);
      expect(system, contains('only as text on screen'));
      expect(system, contains('Amounts written on screen count as stated'));
      final user = chat.requests.single[1]['content']!;
      expect(user, contains('The video has no caption.'));
      expect(user, contains('on-screen text'));
      expect(r.recipe.extractionMethod, 'video');
      expect(r.recipe.ingredientGroups.single.items.first.raw, '1 katori toor dal');
      expect(h.stages, contains('Gemini is watching the video'));
    });

    test('muxed formats only (TikTok-style): the muxed file nearest 480p, one part', () async {
      final bridge = FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json', {'formats': muxedFormats}));
      bridge.files['video'] = await tempFile(tmp, 5000, name: 'video', ext: 'mp4');
      final h = Harness(bridge);
      expect(await h.run(igReel, gemini), isA<ResultOk>());
      expect(bridge.downloads, [(name: 'video', format: 'b', sort: 'res:480,+size,+br')]);
      final chat = h.mediaChats.single;
      expect(chat.media.single, isA<InlineMedia>().having((m) => m.fps, 'fps', clipFps));
      expect(chat.requests.single[1]['content'], contains('The video is attached, with its sound.'));
    });

    test('clip over 3 minutes: LOW resolution, still 1 fps', () async {
      final bridge = FakeBridge(
        meta: info('ytdlp_instagram_reel_short_caption.json', {'duration': 200, 'formats': dashFormats}),
      );
      bridge.files['video'] = await tempFile(tmp, 3000, name: 'video', ext: 'mp4');
      bridge.files['audio'] = await tempFile(tmp, 2000);
      final h = Harness(bridge);
      expect(await h.run(igReel, gemini), isA<ResultOk>());
      expect(h.mediaChats.single.resolution, MediaResolution.low);
      expect((h.mediaChats.single.media.first as InlineMedia).fps, clipFps);
    });

    test('video over $maxClipMinutes minutes: audio only, no video download', () async {
      final bridge = FakeBridge(
        meta: info('ytdlp_instagram_reel_short_caption.json', {'duration': 8 * 60, 'formats': dashFormats}),
      );
      bridge.files['audio'] = await tempFile(tmp, 2000);
      final h = Harness(bridge);
      expect(await h.run(igReel, gemini), isA<ResultOk>());
      expect(bridge.downloads, [(name: 'audio', format: 'ba/b', sort: '+size,+br,+res')]);
      final chat = h.mediaChats.single;
      expect(chat.media.single, isA<InlineMedia>().having((m) => (m.mimeType, m.fps), 'part', ('audio/m4a', null)));
      expect(chat.resolution, isNull);
      expect(chat.requests.single[1]['content'], contains("The video's audio is attached."));
    });

    test('video download fails (e.g. too big): falls back to the audio', () async {
      final bridge = FakeBridge(
        meta: info('ytdlp_instagram_reel_short_caption.json', {'formats': dashFormats}),
        downloadErrors: {'video': 'File is larger than max-filesize'},
      );
      bridge.files['audio'] = await tempFile(tmp, 2000);
      final h = Harness(bridge);
      expect(await h.run(igReel, gemini), isA<ResultOk>());
      expect(bridge.downloads.map((d) => d.name), ['video', 'audio']);
      expect(h.mediaChats.single.media.single, isA<InlineMedia>().having((m) => m.mimeType, 'mime', 'audio/m4a'));
    });

    test('the model refuses the clip (HTTP 400, e.g. too many tokens): falls back to the audio', () async {
      final bridge = FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json', {'formats': dashFormats}));
      bridge.files['video'] = await tempFile(tmp, 3000, name: 'video', ext: 'mp4');
      bridge.files['audio'] = await tempFile(tmp, 2000);
      final h = Harness(
        bridge,
        media: [
          const LlmError('LLM HTTP 400: too many tokens', statusCode: 400, kind: LlmErrorKind.http),
          draftJson,
        ],
      );
      expect(await h.run(igReel, gemini), isA<ResultOk>());
      expect(h.mediaChats.map((c) => c.media.length), [2, 1]);
    });

    test('clip and audio over 10 MB together: both go through the Files API, deleted after', () async {
      final bridge = FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json', {'formats': dashFormats}));
      bridge.files['video'] = await tempFile(tmp, maxInlineBytes - 100, name: 'video', ext: 'mp4');
      bridge.files['audio'] = await tempFile(tmp, 200, ext: 'webm');
      final files = MockFiles();
      when(() => files.upload(any(), any(), cancelToken: any(named: 'cancelToken'))).thenAnswer(
        (inv) async => (
          name: 'files/${(inv.positionalArguments[1] as String).split('/').first}',
          uri: 'https://g.example/${inv.positionalArguments[1]}',
        ),
      );
      when(() => files.delete(any())).thenAnswer((_) async {});
      final h = Harness(bridge, files: files);
      expect(await h.run(igReel, gemini), isA<ResultOk>());
      final media = h.mediaChats.single.media.cast<FileMedia>();
      expect([for (final m in media) (m.mimeType, m.fps)], [('video/mp4', clipFps), ('audio/webm', clipFps)]);
      verify(() => files.delete('files/video')).called(1);
      verify(() => files.delete('files/audio')).called(1);
      expect(h.stages, contains('uploading the video to Gemini'));
    });

    test('Files API files are deleted even when extraction fails', () async {
      final bridge = FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json'));
      bridge.files['video'] = await tempFile(tmp, maxInlineBytes + 1, name: 'video', ext: 'mp4');
      final files = MockFiles();
      when(() => files.upload(any(), any(), cancelToken: any(named: 'cancelToken')))
          .thenAnswer((_) async => (name: 'files/abc', uri: 'u'));
      when(() => files.delete(any())).thenAnswer((_) async {});
      final h = Harness(bridge, files: files, media: [const LlmError('boom'), const LlmError('boom')]);
      expect(await h.run(igReel, gemini), isA<ResultFailed>());
      verify(() => files.delete('files/abc')).called(1);
    });

    test('upload fails: "upload failed", with the cause in Details', () async {
      final bridge = FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json'));
      bridge.files['video'] = await tempFile(tmp, maxInlineBytes + 1, name: 'video', ext: 'mp4');
      final files = MockFiles();
      when(() => files.upload(any(), any(), cancelToken: any(named: 'cancelToken'))).thenThrow(
        const LlmError(
          'upload to Gemini (sending the file) failed: could not reach the provider (SocketException: reset)',
          kind: LlmErrorKind.upload,
        ),
      );
      final h = Harness(bridge, files: files);
      final r = await h.run(igReel, gemini) as ResultFailed;
      expect(r.reason, FailReason.aiUploadFailed);
      expect(r.detail, startsWith('No HTTP status'));
      expect(r.detail, contains('SocketException: reset'));
      expect(h.log.compose(r.detail), contains('attempt Gemini gemini-x: failed to start (upload)'));
    });

    test('no answer from Gemini: "unreachable", not an API-key error', () async {
      final bridge = FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json', {'description': ''}));
      bridge.files['video'] = await tempFile(tmp, 3000, name: 'video', ext: 'mp4');
      final h = Harness(
        bridge,
        media: [
          const LlmError(
            'Gemini request failed: could not reach the provider (connectionError, HttpException: Connection closed before full header was received)',
            kind: LlmErrorKind.network,
          ),
        ],
      );
      final r = await h.run(igReel, gemini) as ResultFailed;
      expect(r.reason, FailReason.aiUnreachable);
      expect(r.detail, contains('Connection closed before full header was received'));
      final details = h.log.compose(r.detail);
      expect(details, contains('AI calls:\n+'), reason: 'the failed, in-progress call is in the trace');
      expect(details, contains('generate POST stub, try 1'));
      expect(details, contains('Route: video clip'));
      expect(bridge.downloads.map((d) => d.name), ['video'], reason: 'no audio retry on a network failure');
    });

    test('Gemini too slow: "timed out"', () async {
      final bridge = FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json', {'description': ''}));
      bridge.files['video'] = await tempFile(tmp, 3000, name: 'video', ext: 'mp4');
      final h = Harness(
        bridge,
        media: [const LlmError('Gemini request timed out waiting for the answer', kind: LlmErrorKind.timeout)],
      );
      expect((await h.run(igReel, gemini) as ResultFailed).reason, FailReason.aiTimeout);
    });

    test('provider HTTP error: Details lead with the status and the provider message', () async {
      final bridge = FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json', {'description': ''}));
      bridge.files['video'] = await tempFile(tmp, 3000, name: 'video', ext: 'mp4');
      final h = Harness(
        bridge,
        media: [const LlmError('LLM HTTP 503: The model is overloaded', statusCode: 503, kind: LlmErrorKind.http)],
      );
      final r = await h.run(igReel, gemini) as ResultFailed;
      expect((r.reason, r.httpStatus), (FailReason.aiError, 503));
      expect(r.detail.split('\n').first, 'HTTP 503');
      expect(r.detail, contains('The model is overloaded'));
    });

    test('too long and the caption has no ingredients: refused before download or AI', () async {
      final h = Harness(FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json', {'duration': 20 * 60})));
      final r = await h.run(igReel, gemini);
      expect(r, isA<ResultFailed>().having((r) => r.reason, 'reason', FailReason.videoTooLong));
      expect(h.bridge.downloads, isEmpty);
      expect([...h.textChats, ...h.mediaChats], isEmpty);
    });

    test('long video whose caption lists ingredients still imports', () async {
      final h = Harness(FakeBridge(meta: info('ytdlp_youtube_short_caption.json', {'duration': 3600})));
      expect(await h.run(ytShort, gemini), isA<ResultOk>());
    });

    test('Instagram login wall: blocked, suggests pasting the text', () async {
      final h = Harness(FakeBridge(infoError: '[Instagram] C0dEreel: Main webpage is locked behind the login page.'));
      final r = await h.run(igReel, gemini) as ResultBlocked;
      expect(r.message, instagramRestrictedMessage);
      expect(r.message, "This reel is restricted by Instagram and can't be imported. Try pasting the recipe text instead.");
      expect(r.reason, startsWith('login: '));
    });

    test('YouTube age restriction: blocked, honest message', () async {
      final h = Harness(FakeBridge(infoError: '[youtube] abcDEF12345: Sign in to confirm your age.'));
      final r = await h.run(ytShort, gemini) as ResultBlocked;
      expect(r.message, "This YouTube video is age-restricted. SousBro doesn't try to get around that.");
    });

    test('restriction during the video download is blocked too', () async {
      final h = Harness(
        FakeBridge(
          meta: info('ytdlp_instagram_reel_short_caption.json'),
          downloadErrors: {'video': '[Instagram] x: Private video'},
        ),
      );
      expect(await h.run(igReel, gemini), isA<ResultBlocked>());
    });

    test('video and audio downloads fail: caption alone is tried', () async {
      final h = Harness(
        FakeBridge(
          meta: info('ytdlp_instagram_reel_short_caption.json'),
          downloadErrors: {'video': 'Unable to extract video url', 'audio': 'Unable to extract video url'},
        ),
      );
      expect(await h.run(igReel, gemini), isA<ResultOk>());
      expect(h.textChats, hasLength(1));
      expect(h.mediaChats, isEmpty);
    });

    test('provider without video: caption only, never downloads', () async {
      final h = Harness(FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json')));
      expect(await h.run(igReel, custom), isA<ResultOk>());
      expect(h.bridge.downloads, isEmpty);
      expect(h.textChats.single.requests.single[1]['content'], contains('One-pot dal tonight'));
    });

    test('provider without video, caption has no recipe: says audio needs Gemini', () async {
      final h = Harness(
        FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json')),
        text: ['{"error": "no_recipe"}'],
      );
      final r = await h.run(igReel, custom);
      expect(r, isA<ResultFailed>().having((r) => r.reason, 'reason', FailReason.videoNeedsGemini));
    });

    test('provider without video, no caption: needs Gemini without calling the LLM', () async {
      final h = Harness(FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json', {'description': ''})));
      final r = await h.run(igReel, custom);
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
    test('on by default, first check runs and is remembered', () async {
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
      final importer = VideoImporter(bridge: bridge, engine: e, textClient: (_, _) => FakeChat([draftJson]));
      await importer.importUrl(ytShort, VideoPlatform.youtube, ai: gemini);
      expect(bridge.calls, containsAllInOrder(['ensureReady', 'update', 'getInfo']));
    });
  });

  group('ImportService routing', () {
    ImportService svc(VideoImporter? video, AiConfig? ai, FakeAdapter web) => ImportService(
      web: WebImporter(dio: fakeDio(web)),
      loadAi: () async => ai,
      video: video,
    );

    test('caption-only "no recipe": Details keep the header and the caption call (regression)', () async {
      // The reported failure: a provider that can't read video, and the LLM finds no recipe in
      // the caption. Details used to end at the reason, with no "AI calls:" at all.
      final llm = FakeAdapter({
        'https://c.example/chat/completions': (_) => ResponseBody.fromString(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '{"error":"no_recipe"}'},
              },
            ],
          }),
          200,
        ),
      });
      final bridge = FakeBridge(meta: info('ytdlp_instagram_reel_short_caption.json'));
      final video = VideoImporter(
        bridge: bridge,
        textClient: (ai, trace) => LlmClient(ai, dio: fakeDio(llm), trace: trace),
      );
      final last = await svc(video, custom, FakeAdapter()).start(igReel, source: ImportSource.paste).states.last;
      final failed = last as ImportFailed;
      expect(failed.kind, ImportFailure.videoNeedsGemini);
      final d = failed.detail!;
      expect(
        d,
        startsWith('Entry: paste\nProvider: Custom, model c\nVideo reading: no (needs Gemini or OpenRouter)\nURL: '),
      );
      expect(d, contains('Caption: '));
      expect(d, contains('Route: caption only (no provider here can read video)'));
      expect(d, contains('caption only (no provider here can read video): LLM found no recipe'));
      expect(d, contains('AI calls:\n'));
      expect(d, contains('chat POST https://c.example/chat/completions model=c'));
      expect(d, contains('chat -> HTTP 200'));
      expect(d, isNot(contains("apiKey: 'k'")));
    });

    test('share and paste: the same link gives the same route, caption and recipe', () async {
      Future<(List<String>, ImportState)> run(ImportSource source) async {
        final h = Harness(FakeBridge(meta: info('ytdlp_youtube_short_caption.json')));
        final r = svc(h.importer, gemini, FakeAdapter()).start('https://youtu.be/abcDEF12345?si=x', source: source);
        final last = await r.states.last;
        return (r.log.header.where((l) => !l.startsWith('Entry:')).toList(), last);
      }

      final (shareHeader, shareResult) = await run(ImportSource.share);
      final (pasteHeader, pasteResult) = await run(ImportSource.paste);
      expect(shareHeader, pasteHeader);
      expect(shareHeader, contains('Route: caption (it lists ingredients)'));
      expect(shareHeader.firstWhere((l) => l.startsWith('Caption: ')), contains('chars'));
      expect(shareHeader, contains('Provider: Gemini, model gemini-x'));
      expect(shareHeader, contains('Video reading: yes (Gemini)'));
      expect(
        ((shareResult as ImportSucceeded).recipe.title, shareResult.recipe.sourceUrl),
        ((pasteResult as ImportSucceeded).recipe.title, pasteResult.recipe.sourceUrl),
      );
    });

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
      expect(last.message, instagramRestrictedMessage);
    });
  });

  test('AI failures get distinct messages; Details keep status, provider message and trace', () {
    String msg(FailReason r, {int? status}) => (stateForResult(
      ResultFailed(r, 'HTTP 500\nLLM error: boom\nAI calls:\n+0.1s generate', httpStatus: status),
    ) as ImportFailed).message;
    final messages = {
      msg(FailReason.aiError, status: 500),
      msg(FailReason.aiUnreachable),
      msg(FailReason.aiTimeout),
      msg(FailReason.aiUploadFailed),
    };
    expect(messages, hasLength(4));
    expect(msg(FailReason.aiError, status: 500), contains('(HTTP 500)'));
    expect(msg(FailReason.aiUnreachable), startsWith("Couldn't reach your AI provider"));
    expect(msg(FailReason.aiTimeout), contains('took too long'));
    expect(msg(FailReason.aiUploadFailed), contains('Uploading the video to Gemini failed'));
    final state = stateForResult(const ResultFailed(FailReason.aiUnreachable, 'No HTTP status\nx')) as ImportFailed;
    expect((state.kind, state.detail), (ImportFailure.aiError, 'No HTTP status\nx'));
  });

  group('AI chain: retries, model and provider fallbacks, OCR', () {
    const orSelected = AiConfig(
      baseUrl: 'https://openrouter.ai/api/v1',
      model: 'some/text-model',
      apiKey: 'or-key',
      provider: AiProvider.openRouter,
    );
    const geminiKeyed = AiConfig(
      baseUrl: 'https://g.example',
      model: 'gemini-3.8-flash',
      apiKey: 'g-key',
      provider: AiProvider.gemini,
    );
    const videoCatalog = 'https://openrouter.ai/api/v1/models?input_modalities=video';

    Route catalog(List<Map<String, Object?>> models) =>
        (_) => ResponseBody.fromString(jsonEncode({'data': models}), 200);
    Map<String, Object?> model(String id, {String price = '0.000001'}) => {
      'id': id,
      'architecture': {
        'input_modalities': ['text', 'image', 'video'],
      },
      'pricing': {'prompt': price, 'completion': price},
    };

    Future<FakeBridge> reel(Directory tmp, {Object? duration = 42, bool dash = false}) async {
      final bridge = FakeBridge(
        meta: info('ytdlp_instagram_reel_short_caption.json', {
          'description': '',
          'duration': duration,
          if (dash) 'formats': dashFormats else 'formats': muxedFormats,
        }),
      );
      bridge.files['video'] = await tempFile(tmp, 3000, name: 'video', ext: 'mp4');
      bridge.files['audio'] = await tempFile(tmp, 2000);
      return bridge;
    }

    test('Gemini model fallback: 503 on the user model, then gemini-flash-latest answers', () async {
      final h = Harness(
        await reel(tmp),
        media: [const LlmError('model overloaded (HTTP 503): high demand', statusCode: 503), draftJson],
      );
      const chain = AiChain(
        providers: [geminiKeyed],
        selected: AiProvider.gemini,
        geminiFallbackModels: ['gemini-flash-latest', 'gemini-flash-lite-latest'],
      );
      final r = await h.run(igReel, geminiKeyed, chain: chain);
      expect(r, isA<ResultOk>());
      expect(h.mediaModels, ['gemini-3.8-flash', 'gemini-flash-latest']);
      final t = h.log.trace.toString();
      expect(t, contains('attempt Gemini gemini-3.8-flash: failed (HTTP 503)'));
      expect(t, contains('attempt Gemini gemini-flash-latest: answered'));
      expect(h.stages, contains('trying Gemini gemini-flash-latest'));
    });

    test('fallback models the key does not have are skipped', () {
      const chain = AiChain(
        providers: [geminiKeyed],
        selected: AiProvider.gemini,
        geminiFallbackModels: ['gemini-flash-latest', 'gemini-flash-lite-latest', 'gemini-3.8-flash'],
        geminiAvailable: {'gemini-3.8-flash', 'gemini-flash-lite-latest'},
      );
      expect(chain.geminiModels, ['gemini-3.8-flash', 'gemini-flash-lite-latest']);
    });

    test(
      'OpenRouter selected + a Gemini key: OpenRouter has only paid video models, so Gemini reads the clip',
      () async {
        final h = Harness(
          await reel(tmp),
          dio: fakeDio(
            FakeAdapter({
              videoCatalog: catalog([model('google/gemini-pro')]),
            }),
          ),
          openRouterVideo: (_, _, {required parts, required note, required extraBody}) =>
              throw StateError('a paid model must never be used automatically'),
        );
        const chain = AiChain(providers: [orSelected, geminiKeyed], selected: AiProvider.openRouter);
        final r = await h.run(igReel, orSelected, chain: chain);
        expect(r, isA<ResultOk>());
        expect(h.mediaModels, ['gemini-3.8-flash']);
        final t = h.log.trace.toString();
        expect(t, contains('attempt OpenRouter video: skipped: paid model'));
        expect(t, contains('attempt Gemini gemini-3.8-flash: answered'));
        expect(t, isNot(contains('or-key')));
        expect(t, isNot(contains('g-key')));
      },
    );

    test('OpenRouter only: a free video model gets the muxed clip as base64, routed to Vertex', () async {
      final captured = <({String model, List<Map<String, Object?>> parts, Map<String, Object?> extra, String note})>[];
      final h = Harness(
        await reel(tmp),
        dio: fakeDio(
          FakeAdapter({
            videoCatalog: catalog([
              model('google/gemini-pro'),
              model('google/gemini-flash:free', price: '0'),
              model('other/vid:free', price: '0'),
            ]),
          }),
        ),
        openRouterVideo: (ai, trace, {required parts, required note, required extraBody}) {
          captured.add((model: ai.model, parts: parts, extra: extraBody, note: note));
          return FakeChat([draftJson], trace: trace);
        },
      );
      const chain = AiChain(providers: [orSelected], selected: AiProvider.openRouter);
      final r = await h.run(igReel, orSelected, chain: chain);
      expect(r, isA<ResultOk>());
      final c = captured.single;
      expect(c.model, 'google/gemini-flash:free'); // free, and Google first
      final url = (c.parts.single['video_url']! as Map)['url']! as String;
      expect(url, startsWith('data:video/mp4;base64,'));
      expect(c.parts.single['type'], 'video_url');
      expect(c.extra, {
        'provider': {
          'only': ['google-vertex'],
          'allow_fallbacks': false,
        },
      });
      expect(c.note, contains('base64'));
      expect(h.log.trace.toString(), isNot(contains('base64,')), reason: 'never the media bytes');
    });

    test('paid models allowed in Settings: a paid OpenRouter video model may be used', () async {
      String? used;
      final h = Harness(
        await reel(tmp),
        dio: fakeDio(
          FakeAdapter({
            videoCatalog: catalog([model('google/gemini-pro')]),
          }),
        ),
        openRouterVideo: (ai, trace, {required parts, required note, required extraBody}) {
          used = ai.model;
          return FakeChat([draftJson], trace: trace);
        },
      );
      const chain = AiChain(providers: [orSelected], selected: AiProvider.openRouter, allowPaid: true);
      expect(await h.run(igReel, orSelected, chain: chain), isA<ResultOk>());
      expect(used, 'google/gemini-pro');
    });

    test('no AI can read the video: on-device OCR text + caption go to the text model', () async {
      final ocr = FakeOcr(const OcrText(frames: 42, kept: 5, text: '2 cups rice\n1 tbsp ghee\nSalt to taste'));
      final bridge = await reel(tmp);
      final h = Harness(
        bridge,
        ocr: ocr,
        dio: fakeDio(
          FakeAdapter({
            videoCatalog: catalog([model('google/gemini-pro')]),
          }),
        ),
      );
      const chain = AiChain(providers: [orSelected], selected: AiProvider.openRouter);
      final r = await h.run(igReel, orSelected, chain: chain);
      expect(r, isA<ResultOk>());
      expect(ocr.paths, [bridge.files['video']]);
      final user = h.textChats.single.requests.single[1]['content']!;
      expect(user, contains('On-screen text of the video, read on the phone with OCR'));
      expect(user, contains('1 tbsp ghee'));
      final header = h.log.header.join('\n');
      expect(header, contains('OCR: 42 frames, 5 kept'));
      expect(header, contains('Route: OCR text + caption'));
      expect(h.log.trace.toString(), contains('attempt OpenRouter video: skipped: paid model'));
    });

    test('OCR data not downloaded: the failure says so (the app offers the download)', () async {
      final h = Harness(
        await reel(tmp),
        ocr: FakeOcr(const OcrSkipped('the on-screen text reader is not downloaded yet (7.4 MB)', dataMissing: true)),
        dio: fakeDio(FakeAdapter({videoCatalog: catalog([])})),
      );
      const chain = AiChain(providers: [orSelected], selected: AiProvider.openRouter);
      final r = await h.run(igReel, orSelected, chain: chain) as ResultFailed;
      expect(r.ocrDataMissing, isTrue);
      expect(
        h.log.header.join('\n'),
        contains('OCR: skipped (the on-screen text reader is not downloaded yet (7.4 MB))'),
      );
    });

    test('"Video: length unknown": the duration is probed after download, so a short clip gets MEDIUM', () async {
      final bridge = await reel(tmp, duration: null)
        ..probed = 37;
      final h = Harness(bridge);
      expect(await h.run(igReel, gemini), isA<ResultOk>());
      expect(bridge.calls, contains('probe'));
      expect(h.mediaChats.single.resolution, MediaResolution.medium);
      expect(h.log.header.join('\n'), contains('Video: probed length 37 s'));
    });

    test('a probed length over 3 minutes gets LOW', () async {
      final bridge = await reel(tmp, duration: null)
        ..probed = 200;
      final h = Harness(bridge);
      expect(await h.run(igReel, gemini), isA<ResultOk>());
      expect(h.mediaChats.single.resolution, MediaResolution.low);
    });

    test('a failed import keeps its clip; a retry with the same id reuses it, no download', () async {
      final bridge = await reel(tmp);
      final failing = Harness(bridge, media: [const LlmError('busy (HTTP 503)', statusCode: 503)]);
      expect(await failing.run(igReel, gemini, importId: 'imp-1'), isA<ResultFailed>());
      expect(bridge.retainCalls, ['imp-1']);

      final again = await reel(tmp);
      again.retained['imp-1/video'] = again.files['video']!;
      again.files.clear(); // a download would fail now
      final retry = Harness(again);
      expect(await retry.run(igReel, gemini, importId: 'imp-1'), isA<ResultOk>());
      expect(again.downloads, isEmpty);
      expect(retry.log.trace.toString(), contains('video: reusing the file from the earlier try'));
      expect(again.retainCalls, isEmpty, reason: 'only failed imports keep files');
    });
  });
}

class FakeOcr implements OcrEngine {
  FakeOcr(this.outcome);
  final OcrOutcome outcome;
  final paths = <String>[];

  @override
  Future<OcrOutcome> read(String videoPath, {required String processId}) async {
    paths.add(videoPath);
    return outcome;
  }
}
