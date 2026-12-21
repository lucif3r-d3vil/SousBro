/// Video import on the phone. Port of the Python server's sousbro/importers/video.py, with Gemini
/// watching the video instead of an on-device transcriber.
///
/// 1. No AI key: needs_ai_key, before touching the network.
/// 2. yt-dlp metadata (title, caption, uploader, thumbnail, duration, formats). Restricted:
///    blocked. YouTube on Gemini survives a metadata failure with oEmbed.
/// 3. Caption already lists ingredients: the caption alone goes to the LLM (any provider).
/// 4. Over [maxVideoMinutes]: refused (the caption wasn't enough).
/// 5. Not Gemini: caption only, with a message that the video needs Gemini.
/// 6. Gemini + YouTube: Gemini reads the public video by URL (LOW, 0.2 fps). On a bad-request
///    failure, falls through to step 7.
/// 7. Gemini, clips up to [maxClipMinutes]: download the highest-resolution video-only stream
///    at or below [clipResolution]p plus the audio-only stream (two parts, no merging), or the
///    muxed file chosen the same way when that's all there is. Sent at 1 fps, MEDIUM resolution up to
///    [mediumResolutionMaxSeconds], else LOW. Gemini reads on-screen text and speech.
/// 8. Audio only: longer videos, or when the clip can't be downloaded or is too big for the
///    model. A failed download falls back to the caption.
///
/// Media up to [maxInlineBytes] in total goes inline, larger through the Files API (deleted right
/// after). Every AI call is traced ([AiTrace]); a failure's Details carry the HTTP status, the
/// provider's message and the trace. Temp files are deleted after every import.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:uuid/uuid.dart';

import '../../data/recipe.dart';
import '../../settings/ai_settings.dart';
import '../import_result.dart';
import '../ingredients.dart';
import '../llm/ai_chain.dart';
import '../llm/client.dart';
import '../llm/extract.dart';
import '../llm/gemini.dart';
import '../llm/model_catalog.dart';
import '../llm/retry.dart';
import '../ocr/ocr.dart';
import '../llm/prompts.dart';
import '../llm/trace.dart';
import '../share_url.dart';
import 'video_bridge.dart';
import 'video_engine.dart';
import 'ytdlp_errors.dart';

const maxVideoMinutes = 15;

/// Longer videos are read from their audio only (video frames would cost too many tokens).
const maxClipMinutes = 5;

/// Clips up to this long are read at MEDIUM media resolution, longer ones at LOW.
const mediumResolutionMaxSeconds = 180;

/// The video stream Gemini watches is the highest resolution at or below this (yt-dlp counts
/// the smaller dimension, so a 480x854 reel is 480p), or the smallest above it if none is.
/// Small on-screen text needs the pixels; the file stays small.
const clipResolution = 480;
const maxClipBytes = 100 * 1024 * 1024;
const maxAudioBytes = 300 * 1024 * 1024;
const maxLlmTextChars = 20000;
const minCaptionIngredientLines = 3;

/// A restricted Instagram reel (login wall, private, age). SousBro never signs in to Instagram.
const instagramRestrictedMessage =
    "This reel is restricted by Instagram and can't be imported. Try pasting the recipe text instead.";

/// Leading bullets, emoji and other symbols on caption lines ("🧄 2 cloves garlic").
final _leadSymbols = RegExp(r'^[^\p{L}\p{N}_]+', unicode: true);

/// 3+ caption lines that start with a quantity or unit ("2 cups flour", "- 1 tsp salt").
bool captionHasIngredients(String caption) {
  var count = 0;
  for (final raw in caption.split('\n')) {
    final line = raw.replaceFirst(_leadSymbols, '').trim();
    if (line.isEmpty || line.length > 120) continue;
    final ing = parseIngredient(line);
    if (ing.quantity != null || ing.unit != null) {
      if (++count >= minCaptionIngredientLines) return true;
    }
  }
  return false;
}

final _ytId = RegExp(r'^[A-Za-z0-9_-]{11}$');

/// https://www.youtube.com/watch?v=ID for any YouTube link (watch, Shorts, youtu.be, live,
/// embed), or null.
String? youtubeWatchUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return null;
  final host = uri.host.toLowerCase();
  String? id;
  if (host == 'youtu.be') {
    id = uri.pathSegments.isEmpty ? null : uri.pathSegments.first;
  } else if (host == 'youtube.com' || host.endsWith('.youtube.com') || host.endsWith('youtube-nocookie.com')) {
    final seg = uri.pathSegments;
    if (seg.isNotEmpty && seg.first == 'watch') {
      id = uri.queryParameters['v'];
    } else if (seg.length >= 2 && const {'shorts', 'live', 'embed', 'v'}.contains(seg.first)) {
      id = seg[1];
    }
  }
  return (id != null && _ytId.hasMatch(id)) ? 'https://www.youtube.com/watch?v=$id' : null;
}

/// What we know about the video before reading it.
class VideoMeta {
  const VideoMeta({
    this.webpageUrl,
    this.title,
    this.caption = '',
    this.author,
    this.thumbnail,
    this.durationSec,
    this.hasVideoOnly = false,
    this.hasAudioOnly = false,
  });

  factory VideoMeta.fromYtdlp(Map<String, Object?> info) => VideoMeta(
    webpageUrl: _http(info['webpage_url']),
    title: _str(info['title']),
    caption: _str(info['description']) ?? '',
    author: _ytdlpAuthor(info),
    thumbnail: _http(info['thumbnail']),
    durationSec: (info['duration'] as num?)?.toDouble(),
    hasVideoOnly: _formats(info).any((f) => _hasCodec(f['vcodec']) && f['acodec'] == 'none'),
    hasAudioOnly: _formats(info).any((f) => f['vcodec'] == 'none' && _hasCodec(f['acodec'])),
  );

  final String? webpageUrl;
  final String? title;
  final String caption;
  final String? author;
  final String? thumbnail;
  final double? durationSec;

  /// The site offers separate video and audio streams (Instagram/YouTube DASH).
  final bool hasVideoOnly;
  final bool hasAudioOnly;
}

Iterable<Map<Object?, Object?>> _formats(Map<String, Object?> info) =>
    (info['formats'] is List ? info['formats'] as List : const []).whereType<Map<Object?, Object?>>();

bool _hasCodec(Object? codec) => codec is String && codec.isNotEmpty && codec != 'none';

/// yt-dlp selectors and sort orders ("best" means first in the sort order).
/// Video: largest resolution <= [clipResolution], else the smallest above it; then the smaller file.
const clipSort = 'res:$clipResolution,+size,+br';
const videoOnlyFormat = 'bv';
const muxedFormat = 'b';

/// Audio: the smallest file.
const audioSort = '+size,+br,+res';
const audioOnlyFormat = 'ba';
const audioOrMuxedFormat = 'ba/b';

String? _str(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;
String? _http(Object? v) {
  final s = _str(v);
  return s != null && (s.startsWith('https://') || s.startsWith('http://')) ? s : null;
}

/// Creator handle when yt-dlp has one ("@handle"), else the display name.
String? _ytdlpAuthor(Map<String, Object?> info) {
  final uploaderId = _str(info['uploader_id']);
  if (uploaderId != null && uploaderId.startsWith('@')) return uploaderId;
  return _str(info['channel']) ?? _str(info['uploader']) ?? uploaderId;
}

/// Builds the Gemini client for one set of media parts.
typedef MediaClientFactory = ChatJsonClient Function(
  AiConfig ai,
  List<GeminiMedia> media,
  MediaResolution? resolution,
  AiTrace trace,
);

/// Builds the OpenRouter client that sends a video (`video_url` part) with the text.
typedef OpenRouterVideoFactory = ChatJsonClient Function(
  AiConfig ai,
  AiTrace trace, {
  required List<Map<String, Object?>> parts,
  required String note,
  required Map<String, Object?> extraBody,
});

/// OpenRouter gets the clip as a base64 data URL; above this it is skipped.
const maxOpenRouterVideoBytes = 20 * 1024 * 1024;

/// What's attached to the request, for the text the model gets.
enum _Attached { none, clip, clipAndAudio, audio, youtube, ocr }

class VideoImporter {
  VideoImporter({
    required this.bridge,
    this.engine,
    Dio? dio,
    ChatJsonClient Function(AiConfig ai, AiTrace trace)? textClient,
    MediaClientFactory? mediaClient,
    GeminiFiles Function(AiConfig ai, AiTrace trace)? files,
    OpenRouterVideoFactory? openRouterVideo,
    Retrier? retrier,
    this.ocr,
  }) : _dio =
           dio ??
           Dio(BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 15))),
       _textClient = textClient ?? ((ai, trace) => LlmClient(ai, trace: trace)),
       _mediaClient =
           mediaClient ??
           ((ai, media, resolution, trace) =>
               GeminiNativeClient(ai, media: media, requestedResolution: resolution, trace: trace)),
       _files = files ?? ((ai, trace) => GeminiFiles(ai.apiKey, trace: trace)),
       _openRouterVideo =
           openRouterVideo ??
           ((ai, trace, {required parts, required note, required extraBody}) => LlmClient(
             ai,
             trace: trace,
             mediaParts: parts,
             mediaNote: note,
             extraBody: extraBody,
             timeout: const Duration(minutes: 5),
           )),
       retrier = retrier ?? Retrier();

  final VideoBridge bridge;
  final VideoEngine? engine;

  /// On-device OCR for the no-AI-video fallback (null: skipped).
  final OcrEngine? ocr;
  final Retrier retrier;
  final Dio _dio; // oEmbed and OpenRouter's model list
  final ChatJsonClient Function(AiConfig, AiTrace) _textClient;
  final MediaClientFactory _mediaClient;
  final GeminiFiles Function(AiConfig, AiTrace) _files;
  final OpenRouterVideoFactory _openRouterVideo;

  /// [url] is already clean (cleanShareUrl). Cancelling [cancelToken] stops yt-dlp and AI calls.
  /// [chain] (default: just [ai]) lists every provider to try. With an [importId], a failed
  /// import keeps its downloads for an hour, and a retry with the same id reuses them.
  Future<ImportResult> importUrl(
    String url,
    VideoPlatform platform, {
    required AiConfig? ai,
    AiChain? chain,
    String? importId,
    CancelToken? cancelToken,
    void Function(String stage)? onStage,
    ImportLog? log,
  }) async {
    final stage = onStage ?? (_) {};
    final aiChain = chain ?? (ai == null ? null : AiChain.single(ai));
    final importLog = log ?? ImportLog(secrets: [for (final c in aiChain?.providers ?? const <AiConfig>[]) c.apiKey]);
    if (aiChain == null) {
      return ResultNeedsAiKey(url, '${platform.label} video: reading a video needs an AI key', video: true);
    }
    final pid = const Uuid().v4();
    cancelToken?.whenCancel.then((_) => bridge.cancel(pid).catchError((_) {}));
    ImportResult? result;
    try {
      result = await _import(url, platform, aiChain, pid, importId, cancelToken, stage, importLog);
      return result;
    } finally {
      try {
        final keep = importId != null && result is ResultFailed && !(cancelToken?.isCancelled ?? false);
        if (keep) await bridge.retain(pid, importId);
        await bridge.cleanup(pid);
      } on Object {
        // the next engine start clears the video cache too
      }
    }
  }

  Future<ImportResult> _import(
    String url,
    VideoPlatform platform,
    AiChain chain,
    String pid,
    String? importId,
    CancelToken? cancelToken,
    void Function(String) stage,
    ImportLog log,
  ) async {
    if (!await bridge.isReady()) stage('preparing the video engine (first time only)');
    await bridge.ensureReady();
    await engine?.maybeAutoUpdate(stage);

    final youtube = platform == VideoPlatform.youtube ? youtubeWatchUrl(url) : null;
    final videoAi = chain.gemini != null || chain.openRouter != null;
    stage('reading video info');
    VideoMeta meta;
    var metadataFailed = false;
    try {
      meta = VideoMeta.fromYtdlp(await bridge.getInfo(url, processId: pid));
    } on VideoBridgeError catch (e) {
      final msg = cleanYtdlpMessage(e.message);
      final kind = classifyYtdlpError(msg);
      if (kind is YtdlpRestricted) return _blocked(url, platform, kind.restriction, msg);
      if (youtube != null && videoAi && kind is YtdlpOther) {
        // yt-dlp can't read YouTube right now; Gemini can still watch the public video.
        meta = await _oembed(youtube, cancelToken) ?? const VideoMeta();
        metadataFailed = true;
      } else if (kind is YtdlpNetwork) {
        return ResultFailed(FailReason.unreachable, 'video info: $msg');
      } else {
        return ResultFailed(FailReason.videoUnavailable, 'video info: $msg');
      }
    }

    final steps = AiSteps(chain, trace: log.trace, textClient: _textClient, catalogDio: _dio, cancelToken: cancelToken);
    final run = _Run(this, url, platform, chain, steps, pid, importId, meta, cancelToken, stage, log);
    log.note(
      'Video: ${platform.label}, ${meta.durationSec == null ? 'length unknown (probed after download)' : '${meta.durationSec!.round()} s'}'
      '${metadataFailed ? ', yt-dlp metadata failed (oEmbed used)' : ''}',
    );
    log.note('Caption: ${describeCaption(meta.caption)}');
    log.note('AI chain: ${chain.describe()}${chain.allowPaid ? ' (paid fallbacks allowed)' : ''}');

    if (captionHasIngredients(meta.caption)) {
      log.note('Route: caption (it lists ingredients)');
      stage('reading the recipe from the caption');
      return run.text(_Attached.none);
    }

    final duration = meta.durationSec;
    if (duration != null && duration > maxVideoMinutes * 60) {
      log.note('Route: none (over $maxVideoMinutes min, and the caption has no ingredient list)');
      return ResultFailed(
        FailReason.videoTooLong,
        'video is ${(duration / 60).round()} min, over the $maxVideoMinutes min limit, '
        'and its caption has no ingredient list',
      );
    }

    if (youtube != null && videoAi) {
      log.note('Route: the AI watches the YouTube URL');
      stage(chain.providers.first.isGemini ? 'Gemini is watching the video' : 'the AI is watching the video');
      final r = await run.youtube(youtube);
      if (r is ResultOk || metadataFailed || !_worthMediaFallback(r)) return r;
      // e.g. unlisted video, or the preview feature refused it: download the video instead.
    }

    if (!videoAi && ocr == null) {
      log.note('Route: caption only (no provider here can read video)');
      return run.captionOnly('no provider here can read video');
    }
    if (duration != null && duration > maxClipMinutes * 60) {
      log.note('Route: audio (over $maxClipMinutes min)');
      return run.audio();
    }
    log.note('Route: video clip (≤${clipResolution}p, on-screen text and speech)');
    return run.clip();
  }

  /// After a media failure, try another way unless the key or connection is the problem.
  static bool _worthMediaFallback(ImportResult r) {
    if (r is! ResultFailed || r.reason != FailReason.aiError) return false;
    // Bad key, or quota/busy after every model's retries: another download won't help.
    return !const {401, 403, 429}.contains(r.httpStatus);
  }

  ResultBlocked _blocked(String url, VideoPlatform platform, Restriction r, String detail) {
    final name = platform.label;
    if (platform == VideoPlatform.instagram && r != Restriction.rateLimit) {
      return ResultBlocked(url, null, '${r.name}: $detail', message: instagramRestrictedMessage);
    }
    final what = switch (r) {
      Restriction.private => 'This $name video is private.',
      Restriction.age => 'This $name video is age-restricted.',
      Restriction.audience => 'This $name video is restricted to certain audiences.',
      Restriction.rateLimit => '$name is limiting requests right now. Try again in a few minutes.',
      Restriction.login => '$name requires a login to see this video.',
    };
    final next = switch (r) {
      Restriction.rateLimit => '',
      _ => " SousBro doesn't try to get around that.",
    };
    return ResultBlocked(url, null, '${r.name}: $detail', message: '$what$next');
  }

  /// YouTube's public oEmbed endpoint: title, author and thumbnail without yt-dlp.
  Future<VideoMeta?> _oembed(String watchUrl, CancelToken? cancelToken) async {
    try {
      final r = await _dio.get<String>(
        'https://www.youtube.com/oembed',
        queryParameters: {'url': watchUrl, 'format': 'json'},
        cancelToken: cancelToken,
        options: Options(responseType: ResponseType.plain, validateStatus: (_) => true),
      );
      if (r.statusCode != 200) return null;
      final j = jsonDecode(r.data ?? '') as Map<String, Object?>;
      final authorUrl = _http(j['author_url']);
      final handle = authorUrl == null ? null : RegExp(r'/(@[\w.-]+)$').firstMatch(authorUrl)?.group(1);
      return VideoMeta(
        webpageUrl: watchUrl,
        title: _str(j['title']),
        author: handle ?? _str(j['author_name']),
        thumbnail: _http(j['thumbnail_url']),
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      return null;
    } on Object {
      return null;
    }
  }
}

String _llmText(VideoMeta meta, _Attached attached, {String? ocrText}) {
  const read =
      'Read the recipe from the on-screen text (ingredient cards, lists, overlays), what is said, '
      'and the caption.';
  final parts = [
    if (meta.title != null) 'Video title: ${meta.title}',
    if (meta.caption.isNotEmpty) 'Video caption:\n${meta.caption}',
    if (meta.caption.isEmpty) 'The video has no caption.',
    switch (attached) {
      _Attached.none => null,
      _Attached.clip => 'The video is attached, with its sound. $read',
      _Attached.clipAndAudio =>
        'The video is attached as a silent video plus its sound as a separate audio file. $read',
      _Attached.youtube => 'The video is attached. $read',
      _Attached.audio => "The video's audio is attached. Use what is said, plus the caption.",
      _Attached.ocr =>
        'On-screen text of the video, read on the phone with OCR (one line each, in order; it may '
            'have recognition errors, so fix obvious ones):\n$ocrText',
    },
  ].nonNulls;
  final text = parts.join('\n\n');
  return text.length > maxLlmTextChars ? text.substring(0, maxLlmTextChars) : text;
}

/// One downloaded file and its MIME type.
typedef _Download = ({String path, String mime, int bytes});

/// The media steps of one import, sharing its log and AI chain.
class _Run {
  _Run(
    this.importer,
    this.url,
    this.platform,
    this.chain,
    this.steps,
    this.pid,
    this.importId,
    this.meta,
    this.cancelToken,
    this.stage,
    this.log,
  );

  final VideoImporter importer;
  final String url;
  final VideoPlatform platform;
  final AiChain chain;
  final AiSteps steps;
  final String pid;
  final String? importId;
  final VideoMeta meta;
  final CancelToken? cancelToken;
  final void Function(String) stage;
  final ImportLog log;

  AiTrace get trace => log.trace;
  VideoBridge get bridge => importer.bridge;
  String get sourceUrl => meta.webpageUrl != null ? cleanShareUrl(meta.webpageUrl!) : url;

  /// Gemini files uploaded for this import (deleted at the end of [clip] / [audio]).
  final _uploaded = <(GeminiFiles, GeminiFile)>[];

  FallbackChatClient _fallback(List<AiCandidate> candidates) =>
      FallbackChatClient(candidates, retrier: importer.retrier, trace: trace, onStage: stage);

  Future<ImportResult> extract(ChatJsonClient llm, _Attached attached, {String? ocrText}) async {
    final r = await extractRecipe(
      llm,
      _llmText(meta, attached, ocrText: ocrText),
      sourceUrl,
      sourcePlatform: platform.name,
      imageUrl: meta.thumbnail,
      sourceAuthor: meta.author,
      grounded: false,
      extractionMethod: 'video',
      system: videoSystemPrompt,
      cancelToken: cancelToken,
    );
    return switch (r) {
      Recipe() => ResultOk(r),
      LlmFallback(kind: LlmFallbackKind.aiError, :final reason, :final statusCode, :final errorKind) => ResultFailed(
        failReasonForAi(errorKind),
        _details(reason, statusCode),
        httpStatus: statusCode,
      ),
      LlmFallback(:final reason) => ResultFailed(FailReason.noRecipe, reason),
      _ => ResultFailed(FailReason.noRecipe, 'unexpected extraction result'),
    };
  }

  /// Details for an AI failure: the HTTP status and the provider's message. The import's
  /// header and "AI calls:" trace are added around it by ImportService ([ImportLog.compose]).
  String _details(String reason, int? status) {
    final head = status != null ? 'HTTP $status' : 'No HTTP status: the provider gave no answer';
    return [head, scrubUrls(reason)].join('\n');
  }

  /// A text-only step (caption, or caption plus OCR text) with every provider in order.
  Future<ImportResult> text(_Attached attached, {String? ocrText}) =>
      extract(_fallback(steps.text()), attached, ocrText: ocrText);

  /// Caption only: the last resort. Without any video-capable provider, a "no recipe" says the
  /// video needs Gemini.
  Future<ImportResult> captionOnly(String why) async {
    if (meta.caption.isEmpty) return ResultFailed(FailReason.videoNeedsGemini, why);
    trace.add('caption only: $why');
    stage('reading the recipe from the caption');
    final r = await text(_Attached.none);
    final videoAi = chain.gemini != null || chain.openRouter != null;
    return r is ResultFailed && r.reason == FailReason.noRecipe && !videoAi
        ? ResultFailed(FailReason.videoNeedsGemini, 'caption only (no provider here can read video): ${r.detail}')
        : r;
  }

  /// Step 6: the AI watches a YouTube link: Gemini by URL, then OpenRouter (AI Studio takes YouTube links).
  Future<ImportResult> youtube(String watchUrl) async {
    final candidates = _inChainOrder(
      gemini: () => _geminiCandidates(() async => [YoutubeMedia(watchUrl)], MediaResolution.low),
      openRouter: () =>
          _openRouterCandidate(() async => (url: watchUrl, note: 'video_url YouTube link'), aiStudio: true),
    );
    return extract(_fallback(candidates), _Attached.youtube);
  }

  /// Video candidates in the chain's order: the selected provider first, then Settings > Fallback order.
  List<AiCandidate> _inChainOrder({
    required List<AiCandidate> Function() gemini,
    required AiCandidate Function() openRouter,
  }) => [
    for (final c in chain.providers)
      ...switch (c.provider) {
        AiProvider.gemini => gemini(),
        AiProvider.openRouter => [openRouter()],
        AiProvider.custom => [
          AiCandidate(label: 'Custom ${c.model}', who: busyName(c.provider), skip: 'cannot read video'),
        ],
      },
  ];

  List<AiCandidate> _geminiCandidates(Future<List<GeminiMedia>> Function() media, MediaResolution? resolution) {
    final g = chain.gemini;
    if (g == null) return const [];
    return [
      for (final m in chain.geminiModels)
        AiCandidate(
          label: 'Gemini $m',
          who: 'Google',
          open: () async => (importer._mediaClient(g.withModel(m), await media(), resolution, trace), null),
        ),
    ];
  }

  /// OpenRouter with a video model: the user's own model if OpenRouter is the selected provider and
  /// it takes video, else a free one (paid only when allowed in Settings).
  AiCandidate _openRouterCandidate(Future<({String url, String note})?> Function() video, {required bool aiStudio}) {
    final or = chain.openRouter!;
    return AiCandidate(
      label: 'OpenRouter video',
      who: 'OpenRouter',
      open: () async {
        final List<OpenRouterModel> models;
        try {
          models = await steps.openRouterModels(videoOnly: true);
        } on LlmError catch (e) {
          return (null, 'could not list OpenRouter video models: ${e.message}');
        }
        final own = chain.isSelected(or) ? models.where((m) => m.id == or.model && m.takesVideo).firstOrNull : null;
        final eligible = [
          for (final m in models)
            if (m.takesVideo && (m.isFree || chain.allowPaid)) m,
        ]..sort((a, b) => (a.isGoogle == b.isGoogle) ? 0 : (a.isGoogle ? -1 : 1));
        final model = own ?? eligible.firstOrNull;
        if (model == null) {
          return (null, models.any((m) => m.takesVideo) ? 'paid model' : 'no OpenRouter model takes video');
        }
        final v = await video();
        if (v == null) return (null, 'no single video file with sound for OpenRouter');
        trace.add('OpenRouter video model: ${model.id}${model.isFree ? ' (free)' : ' (paid)'}');
        return (
          importer._openRouterVideo(
            or.withModel(model.id),
            trace,
            parts: [
              {
                'type': 'video_url',
                'video_url': {'url': v.url},
              },
            ],
            note: v.note,
            // Gemini on OpenRouter: base64 video only on Vertex, YouTube links only on AI Studio.
            extraBody: model.isGoogle
                ? {
                    'provider': {
                      'only': [aiStudio ? 'google-ai-studio' : 'google-vertex'],
                      'allow_fallbacks': false,
                    },
                  }
                : const {},
          ),
          null,
        );
      },
    );
  }

  /// Downloads one file (or reuses one kept from an earlier try of this import). Returns a
  /// [_Download], or the [ImportResult] that ends the import (blocked), or a String with why it failed.
  Future<Object> _download(String name, String format, String sort, int maxBytes) async {
    String? path;
    if (importId != null) {
      try {
        path = await bridge.findRetained(importId!, name);
      } on Object {
        path = null;
      }
      if (path != null) trace.add('$name: reusing the file from the earlier try');
    }
    if (path == null) {
      try {
        path = await bridge.download(url, processId: pid, name: name, format: format, sort: sort, maxBytes: maxBytes);
      } on VideoBridgeError catch (e) {
        final msg = cleanYtdlpMessage(e.message);
        final kind = classifyYtdlpError(msg);
        if (kind is YtdlpRestricted) return importer._blocked(url, platform, kind.restriction, msg);
        return '$name download failed: $msg';
      }
    }
    final mime = mimeForMediaPath(path);
    if (mime == null) return 'unsupported $name file: ${path.split('/').last}';
    return (path: path, mime: mime, bytes: await File(path).length());
  }

  /// Step 7: the AI watches a small clip (plus its sound) and reads on-screen text and speech.
  /// Then, if no model could: audio (when the clip was too big), and on-device OCR.
  Future<ImportResult> clip() async {
    final separate = meta.hasVideoOnly;
    final videoAi = chain.gemini != null || chain.openRouter != null;
    if (!videoAi && importer.ocr == null) return captionOnly('no provider here can read video');
    stage('downloading the video');
    final video = await _download('video', separate ? videoOnlyFormat : muxedFormat, clipSort, maxClipBytes);
    if (video is ImportResult) return video;
    if (video is String) {
      trace.add('clip: $video; falling back to the audio');
      return audio();
    }
    final clipFile = video as _Download;
    var duration = meta.durationSec;
    if (duration == null) {
      duration = await bridge.probeDuration(clipFile.path).catchError((Object _) => null);
      log.note('Video: probed length ${duration == null ? 'unknown' : '${duration.round()} s'}');
      if (duration != null && duration > maxClipMinutes * 60) {
        log.note('Route: audio (over $maxClipMinutes min after probing)');
        return audio();
      }
    }
    final files = [clipFile];
    if (separate && meta.hasAudioOnly && chain.gemini != null) {
      stage('downloading the sound');
      final sound = await _download('audio', audioOnlyFormat, audioSort, maxAudioBytes);
      if (sound is ImportResult) return sound;
      if (sound is _Download) {
        files.add(sound);
      } else {
        trace.add('clip: $sound; sending the silent video alone');
      }
    }
    final resolution = duration != null && duration <= mediumResolutionMaxSeconds
        ? MediaResolution.medium
        : MediaResolution.low;
    final attached = files.length == 2 ? _Attached.clipAndAudio : _Attached.clip;

    ImportResult? media;
    try {
      if (videoAi) {
        final candidates = _inChainOrder(
          gemini: () => _geminiCandidates(() => _geminiMedia(files, clipFps), resolution),
          openRouter: () => _openRouterCandidate(() => _openRouterClip(separate ? null : clipFile), aiStudio: false),
        );
        stage(chain.providers.first.isGemini ? 'Gemini is watching the video' : 'the AI is watching the video');
        media = await extract(_fallback(candidates), attached);
        if (media is ResultOk) return media;
        if (media is ResultFailed &&
            media.reason == FailReason.aiError &&
            const {400, 413}.contains(media.httpStatus) &&
            chain.gemini != null) {
          // e.g. too many tokens for this model: the audio is much smaller.
          trace.add('clip: HTTP ${media.httpStatus} for the video; trying the audio');
          final a = await audio(keepCaptionFallback: false);
          if (a is ResultOk) return a;
        }
      } else {
        trace.add('clip: no provider here can read video; trying on-device OCR');
      }
    } finally {
      await _deleteUploads();
    }

    final o = await _ocr(clipFile);
    if (o is ResultOk) return o;
    if (media is ResultFailed) {
      return o is ResultFailed && o.ocrDataMissing
          ? ResultFailed(media.reason, media.detail, httpStatus: media.httpStatus, ocrDataMissing: true)
          : media;
    }
    if (o is ResultFailed && o.ocrDataMissing) {
      final c = await captionOnly('no provider here can read video, and ${o.detail}');
      return c is ResultFailed ? ResultFailed(c.reason, c.detail, httpStatus: c.httpStatus, ocrDataMissing: true) : c;
    }
    if (o != null) return o;
    return captionOnly('no AI could read the video, and OCR found no text');
  }

  /// The no-AI-video fallback: OCR the clip on the phone, then caption + on-screen text to any
  /// text model. Null when OCR found nothing.
  Future<ImportResult?> _ocr(_Download clip) async {
    final engine = importer.ocr;
    if (engine == null) return null;
    stage('reading on-screen text on the phone');
    final o = await engine.read(clip.path, processId: pid);
    switch (o) {
      case OcrSkipped(:final reason, :final dataMissing):
        log.note('OCR: skipped ($reason)');
        return dataMissing
            ? ResultFailed(FailReason.videoNeedsGemini, 'OCR skipped: $reason', ocrDataMissing: true)
            : null;
      case OcrText(:final frames, :final kept, :final text):
        log.note('OCR: $frames frames, $kept kept after skipping near-duplicates, ${text.length} chars');
        if (text.trim().isEmpty) return null;
        stage('reading the recipe from the on-screen text');
        log.note('Route: OCR text + caption');
        return this.text(_Attached.ocr, ocrText: text);
    }
  }

  /// A single file with sound for OpenRouter (its video formats only), as a base64 data URL.
  Future<({String url, String note})?> _openRouterClip(_Download? muxed) async {
    var file = muxed;
    if (file == null) {
      stage('downloading the video with sound');
      final d = await _download('muxed', muxedFormat, clipSort, maxClipBytes);
      if (d is! _Download) {
        trace.add('OpenRouter clip: ${d is String ? d : 'not available'}');
        return null;
      }
      file = d;
    }
    if (!file.mime.startsWith('video/')) return null;
    if (file.bytes > maxOpenRouterVideoBytes) {
      trace.add('OpenRouter clip: ${formatBytes(file.bytes)} is over ${formatBytes(maxOpenRouterVideoBytes)}');
      return null;
    }
    final data = base64Encode(await File(file.path).readAsBytes());
    return (url: 'data:${file.mime};base64,$data', note: 'video_url ${file.mime} ${formatBytes(file.bytes)} base64');
  }

  /// Step 8: the smallest file with sound (audio-only, else muxed), for Gemini only.
  Future<ImportResult> audio({bool keepCaptionFallback = true}) async {
    if (chain.gemini == null) return captionOnly('reading the audio needs Gemini');
    stage('downloading audio');
    final a = await _download('audio', audioOrMuxedFormat, audioSort, maxAudioBytes);
    if (a is ImportResult) return a;
    if (a is String) {
      return keepCaptionFallback ? captionOnly(a) : ResultFailed(FailReason.videoUnavailable, a);
    }
    final file = a as _Download;
    final isVideo = file.mime.startsWith('video/');
    try {
      return await extract(
        _fallback(
          _geminiCandidates(
            () => _geminiMedia([file], isVideo ? youtubeFps : null),
            isVideo ? MediaResolution.low : null,
          ),
        ),
        isVideo ? _Attached.clip : _Attached.audio,
      );
    } finally {
      await _deleteUploads();
    }
  }

  /// Inline up to [maxInlineBytes] in total, else every part through the Files API (with
  /// retries; deleted after the step). Uploaded once and shared by the Gemini fallback models.
  Future<List<GeminiMedia>>? _geminiMediaFuture;
  List<_Download>? _geminiMediaFiles;

  Future<List<GeminiMedia>> _geminiMedia(List<_Download> files, double? fps) {
    if (_geminiMediaFuture != null && identical(_geminiMediaFiles, files)) return _geminiMediaFuture!;
    _geminiMediaFiles = files;
    return _geminiMediaFuture = _prepareGeminiMedia(files, fps);
  }

  Future<List<GeminiMedia>> _prepareGeminiMedia(List<_Download> files, double? fps) async {
    final total = files.fold<int>(0, (n, f) => n + f.bytes);
    if (total <= maxInlineBytes) {
      return [for (final f in files) InlineMedia(await File(f.path).readAsBytes(), f.mime, fps: fps)];
    }
    stage(
      files.length == 1 && files.single.mime.startsWith('audio/')
          ? 'uploading audio to Gemini'
          : 'uploading the video to Gemini',
    );
    final api = importer._files(chain.gemini!, trace);
    final media = <GeminiMedia>[];
    for (final f in files) {
      final u = await importer.retrier.run(
        () => api.upload(f.path, f.mime, cancelToken: cancelToken),
        who: 'Google',
        trace: trace,
        cancelToken: cancelToken,
        onRetry: stage,
      );
      _uploaded.add((api, u));
      media.add(FileMedia(u.uri, f.mime, fps: fps, sizeBytes: f.bytes));
    }
    return media;
  }

  Future<void> _deleteUploads() async {
    for (final (api, u) in _uploaded) {
      await api.delete(u.name);
    }
    _uploaded.clear();
    _geminiMediaFuture = null;
    _geminiMediaFiles = null;
  }
}
