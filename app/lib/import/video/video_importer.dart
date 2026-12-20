/// Video import on the phone. Port of the Python server's sousbro/importers/video.py, with Gemini
/// reading the audio instead of an on-device transcriber.
///
/// 1. No AI key: needs_ai_key, before touching the network.
/// 2. yt-dlp metadata (title, caption, uploader, thumbnail, duration). Restricted: blocked.
///    YouTube on Gemini survives a metadata failure with oEmbed (title, author, thumbnail).
/// 3. Caption already lists ingredients: the caption alone goes to the LLM (any provider).
/// 4. Over [maxVideoMinutes]: refused (the caption wasn't enough).
/// 5. Not Gemini: caption only, with a message that audio needs Gemini.
/// 6. Gemini + YouTube: Gemini reads the public video by URL. Falls back to step 7 on failure.
/// 7. Gemini: download the smallest audio file, send it inline (<= 14 MB) or via the Files API
///    (deleted right after), plus the caption. A failed download falls back to the caption.
///
/// Temp files are deleted after every import ([VideoBridge.cleanup] in `finally`).
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:uuid/uuid.dart';

import '../../data/recipe.dart';
import '../../settings/ai_settings.dart';
import '../import_result.dart';
import '../ingredients.dart';
import '../llm/client.dart';
import '../llm/extract.dart';
import '../llm/gemini.dart';
import '../llm/prompts.dart';
import '../share_url.dart';
import 'video_bridge.dart';
import 'video_engine.dart';
import 'ytdlp_errors.dart';

const maxVideoMinutes = 15;
const maxAudioBytes = 300 * 1024 * 1024;
const maxLlmTextChars = 20000;
const minCaptionIngredientLines = 3;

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
  const VideoMeta({this.webpageUrl, this.title, this.caption = '', this.author, this.thumbnail, this.durationSec});

  factory VideoMeta.fromYtdlp(Map<String, Object?> info) => VideoMeta(
    webpageUrl: _http(info['webpage_url']),
    title: _str(info['title']),
    caption: _str(info['description']) ?? '',
    author: _ytdlpAuthor(info),
    thumbnail: _http(info['thumbnail']),
    durationSec: (info['duration'] as num?)?.toDouble(),
  );

  final String? webpageUrl;
  final String? title;
  final String caption;
  final String? author;
  final String? thumbnail;
  final double? durationSec;
}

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

class VideoImporter {
  VideoImporter({
    required this.bridge,
    this.engine,
    Dio? dio,
    ChatJsonClient Function(AiConfig ai)? textClient,
    ChatJsonClient Function(AiConfig ai, GeminiMedia media)? mediaClient,
    GeminiFiles Function(AiConfig ai)? files,
  }) : _dio = dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 15))),
       _textClient = textClient ?? LlmClient.new,
       _mediaClient = mediaClient ?? ((ai, media) => GeminiNativeClient(ai, media: media)),
       _files = files ?? ((ai) => GeminiFiles(ai.apiKey));

  final VideoBridge bridge;
  final VideoEngine? engine;
  final Dio _dio; // oEmbed only
  final ChatJsonClient Function(AiConfig) _textClient;
  final ChatJsonClient Function(AiConfig, GeminiMedia) _mediaClient;
  final GeminiFiles Function(AiConfig) _files;

  /// [url] is already clean (cleanShareUrl). Cancelling [cancelToken] stops yt-dlp and AI calls.
  Future<ImportResult> importUrl(
    String url,
    VideoPlatform platform, {
    required AiConfig? ai,
    CancelToken? cancelToken,
    void Function(String stage)? onStage,
  }) async {
    final stage = onStage ?? (_) {};
    if (ai == null) {
      return ResultNeedsAiKey(url, '${platform.label} video: reading a video needs an AI key', video: true);
    }
    final pid = const Uuid().v4();
    cancelToken?.whenCancel.then((_) => bridge.cancel(pid).catchError((_) {}));
    try {
      return await _import(url, platform, ai, pid, cancelToken, stage);
    } finally {
      try {
        await bridge.cleanup(pid);
      } on Object {
        // the next engine start clears the video cache too
      }
    }
  }

  Future<ImportResult> _import(
    String url,
    VideoPlatform platform,
    AiConfig ai,
    String pid,
    CancelToken? cancelToken,
    void Function(String) stage,
  ) async {
    if (!await bridge.isReady()) stage('preparing the video engine (first time only)');
    await bridge.ensureReady();
    await engine?.maybeAutoUpdate(stage);

    final youtube = platform == VideoPlatform.youtube ? youtubeWatchUrl(url) : null;
    stage('reading video info');
    VideoMeta meta;
    var metadataFailed = false;
    try {
      meta = VideoMeta.fromYtdlp(await bridge.getInfo(url, processId: pid));
    } on VideoBridgeError catch (e) {
      final msg = cleanYtdlpMessage(e.message);
      final kind = classifyYtdlpError(msg);
      if (kind is YtdlpRestricted) return _blocked(url, platform, kind.restriction, msg);
      if (youtube != null && ai.isGemini && kind is YtdlpOther) {
        // yt-dlp can't read YouTube right now; Gemini can still watch the public video.
        meta = await _oembed(youtube, cancelToken) ?? const VideoMeta();
        metadataFailed = true;
      } else if (kind is YtdlpNetwork) {
        return ResultFailed(FailReason.unreachable, 'video info: $msg');
      } else {
        return ResultFailed(FailReason.videoUnavailable, 'video info: $msg');
      }
    }

    final sourceUrl = meta.webpageUrl != null ? cleanShareUrl(meta.webpageUrl!) : url;
    Future<ImportResult> extract(ChatJsonClient llm, {required bool withMedia}) async {
      final r = await extractRecipe(
        llm,
        _llmText(meta, withMedia: withMedia),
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
        LlmFallback(kind: LlmFallbackKind.aiError, :final reason, :final statusCode) => ResultFailed(
          FailReason.aiError,
          reason,
          httpStatus: statusCode,
        ),
        LlmFallback(:final reason) => ResultFailed(FailReason.noRecipe, reason),
        _ => ResultFailed(FailReason.noRecipe, 'unexpected extraction result'),
      };
    }

    if (captionHasIngredients(meta.caption)) {
      stage('reading the recipe from the caption');
      return extract(_textClient(ai), withMedia: false);
    }

    final duration = meta.durationSec;
    if (duration != null && duration > maxVideoMinutes * 60) {
      return ResultFailed(
        FailReason.videoTooLong,
        'video is ${(duration / 60).round()} min, over the $maxVideoMinutes min limit, '
        'and its caption has no ingredient list',
      );
    }

    if (!ai.isGemini) {
      if (meta.caption.isEmpty) {
        return const ResultFailed(FailReason.videoNeedsGemini, 'no caption, and this provider cannot read audio');
      }
      stage('reading the recipe from the caption');
      final r = await extract(_textClient(ai), withMedia: false);
      return r is ResultFailed && r.reason == FailReason.noRecipe
          ? ResultFailed(FailReason.videoNeedsGemini, 'caption only (provider cannot read audio): ${r.detail}')
          : r;
    }

    if (youtube != null) {
      stage('Gemini is watching the video');
      final r = await extract(_mediaClient(ai, YoutubeMedia(youtube)), withMedia: true);
      if (r is ResultOk || metadataFailed || !_worthAudioFallback(r)) return r;
      // e.g. unlisted video, or the preview feature refused it: download the audio instead.
    }

    return _audioPath(url, platform, ai, pid, meta, cancelToken, stage, extract);
  }

  /// After a YouTube-URL failure, try the audio unless the key or quota is the problem.
  bool _worthAudioFallback(ImportResult r) {
    if (r is! ResultFailed || r.reason != FailReason.aiError) return false;
    return !const {401, 403, 429}.contains(r.httpStatus);
  }

  Future<ImportResult> _audioPath(
    String url,
    VideoPlatform platform,
    AiConfig ai,
    String pid,
    VideoMeta meta,
    CancelToken? cancelToken,
    void Function(String) stage,
    Future<ImportResult> Function(ChatJsonClient, {required bool withMedia}) extract,
  ) async {
    Future<ImportResult> captionOnly(String why) async {
      if (meta.caption.isEmpty) return ResultFailed(FailReason.videoUnavailable, why);
      stage('reading the recipe from the caption');
      return extract(_textClient(ai), withMedia: false);
    }

    stage('downloading audio');
    final String path;
    try {
      path = await bridge.downloadAudio(url, processId: pid, maxBytes: maxAudioBytes);
    } on VideoBridgeError catch (e) {
      final msg = cleanYtdlpMessage(e.message);
      final kind = classifyYtdlpError(msg);
      if (kind is YtdlpRestricted) return _blocked(url, platform, kind.restriction, msg);
      return captionOnly('audio download failed: $msg');
    }
    final mime = mimeForMediaPath(path);
    if (mime == null) return captionOnly('unsupported audio file: ${path.split('/').last}');

    final file = File(path);
    final size = await file.length();
    if (size <= maxInlineAudioBytes) {
      stage('reading the recipe from the audio');
      return extract(_mediaClient(ai, InlineMedia(await file.readAsBytes(), mime)), withMedia: true);
    }
    stage('uploading audio to Gemini');
    final files = _files(ai);
    final GeminiFile uploaded;
    try {
      uploaded = await files.upload(path, mime, cancelToken: cancelToken);
    } on LlmError catch (e) {
      return ResultFailed(FailReason.aiError, 'LLM error: ${e.message}', httpStatus: e.statusCode);
    }
    try {
      stage('reading the recipe from the audio');
      return await extract(_mediaClient(ai, FileMedia(uploaded.uri, mime)), withMedia: true);
    } finally {
      await files.delete(uploaded.name);
    }
  }

  ResultBlocked _blocked(String url, VideoPlatform platform, Restriction r, String detail) {
    final name = platform.label;
    final what = switch (r) {
      Restriction.private => 'This $name video is private.',
      Restriction.age => 'This $name video is age-restricted.',
      Restriction.audience => 'This $name video is restricted to certain audiences.',
      Restriction.rateLimit => '$name is limiting requests right now. Try again in a few minutes.',
      Restriction.login => '$name requires a login to see this video.',
    };
    final next = switch ((platform, r)) {
      (_, Restriction.rateLimit) => '',
      (VideoPlatform.instagram, _) => ' Instagram login is coming soon.',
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

String _llmText(VideoMeta meta, {required bool withMedia}) {
  final parts = [
    if (meta.title != null) 'Video title: ${meta.title}',
    if (meta.caption.isNotEmpty) 'Video caption:\n${meta.caption}',
    if (meta.caption.isEmpty) 'The video has no caption.',
    if (withMedia) 'The video (or its audio) is attached. Use what is said and shown, plus the caption.',
  ];
  final text = parts.join('\n\n');
  return text.length > maxLlmTextChars ? text.substring(0, maxLlmTextChars) : text;
}
