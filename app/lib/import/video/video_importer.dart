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
import '../llm/client.dart';
import '../llm/extract.dart';
import '../llm/gemini.dart';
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

/// What's attached to the request, for the text the model gets.
enum _Attached { none, clip, clipAndAudio, audio, youtube }

class VideoImporter {
  VideoImporter({
    required this.bridge,
    this.engine,
    Dio? dio,
    ChatJsonClient Function(AiConfig ai, AiTrace trace)? textClient,
    MediaClientFactory? mediaClient,
    GeminiFiles Function(AiConfig ai, AiTrace trace)? files,
  }) : _dio =
           dio ??
           Dio(BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 15))),
       _textClient = textClient ?? ((ai, trace) => LlmClient(ai, trace: trace)),
       _mediaClient =
           mediaClient ??
           ((ai, media, resolution, trace) =>
               GeminiNativeClient(ai, media: media, requestedResolution: resolution, trace: trace)),
       _files = files ?? ((ai, trace) => GeminiFiles(ai.apiKey, trace: trace));

  final VideoBridge bridge;
  final VideoEngine? engine;
  final Dio _dio; // oEmbed only
  final ChatJsonClient Function(AiConfig, AiTrace) _textClient;
  final MediaClientFactory _mediaClient;
  final GeminiFiles Function(AiConfig, AiTrace) _files;

  /// [url] is already clean (cleanShareUrl). Cancelling [cancelToken] stops yt-dlp and AI calls.
  Future<ImportResult> importUrl(
    String url,
    VideoPlatform platform, {
    required AiConfig? ai,
    CancelToken? cancelToken,
    void Function(String stage)? onStage,
    ImportLog? log,
  }) async {
    final stage = onStage ?? (_) {};
    final importLog = log ?? ImportLog(secrets: [?ai?.apiKey]);
    if (ai == null) {
      return ResultNeedsAiKey(url, '${platform.label} video: reading a video needs an AI key', video: true);
    }
    final pid = const Uuid().v4();
    cancelToken?.whenCancel.then((_) => bridge.cancel(pid).catchError((_) {}));
    try {
      return await _import(url, platform, ai, pid, cancelToken, stage, importLog);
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
    ImportLog log,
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

    final run = _Run(this, url, platform, ai, pid, meta, cancelToken, stage, log.trace);
    log.note('Video: ${platform.label}, ${meta.durationSec == null ? 'length unknown' : '${meta.durationSec!.round()} s'}'
        '${metadataFailed ? ', yt-dlp metadata failed (oEmbed used)' : ''}');
    log.note('Caption: ${describeCaption(meta.caption)}');

    if (captionHasIngredients(meta.caption)) {
      log.note('Route: caption (it lists ingredients)');
      stage('reading the recipe from the caption');
      return run.extract(_textClient(ai, log.trace), _Attached.none);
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

    if (!ai.isGemini) {
      log.note('Route: caption only (provider ${ai.provider.label} cannot read video)');
      if (meta.caption.isEmpty) {
        return const ResultFailed(FailReason.videoNeedsGemini, 'no caption, and this provider cannot read video');
      }
      stage('reading the recipe from the caption');
      final r = await run.extract(_textClient(ai, log.trace), _Attached.none);
      return r is ResultFailed && r.reason == FailReason.noRecipe
          ? ResultFailed(FailReason.videoNeedsGemini, 'caption only (provider cannot read video): ${r.detail}')
          : r;
    }

    if (youtube != null) {
      log.note('Route: Gemini watches the YouTube URL');
      stage('Gemini is watching the video');
      final r = await run.extract(
        _mediaClient(ai, [YoutubeMedia(youtube)], MediaResolution.low, run.trace),
        _Attached.youtube,
      );
      if (r is ResultOk || metadataFailed || !_worthMediaFallback(r)) return r;
      // e.g. unlisted video, or the preview feature refused it: download the video instead.
    }

    if (duration != null && duration > maxClipMinutes * 60) {
      log.note('Route: audio (over $maxClipMinutes min)');
      return run.audio();
    }
    log.note('Route: video clip (≤${clipResolution}p, on-screen text and speech)');
    return run.clip();
  }

  /// After a media failure, try another way unless the key, quota or connection is the problem.
  static bool _worthMediaFallback(ImportResult r) {
    if (r is! ResultFailed || r.reason != FailReason.aiError) return false;
    return !const {401, 403, 429}.contains(r.httpStatus);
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

String _llmText(VideoMeta meta, _Attached attached) {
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
    },
  ].nonNulls;
  final text = parts.join('\n\n');
  return text.length > maxLlmTextChars ? text.substring(0, maxLlmTextChars) : text;
}

/// One downloaded file and its MIME type.
typedef _Download = ({String path, String mime, int bytes});

/// The media steps of one import, sharing its trace.
class _Run {
  _Run(this.importer, this.url, this.platform, this.ai, this.pid, this.meta, this.cancelToken, this.stage, this.trace);

  final VideoImporter importer;
  final String url;
  final VideoPlatform platform;
  final AiConfig ai;
  final String pid;
  final VideoMeta meta;
  final CancelToken? cancelToken;
  final void Function(String) stage;
  final AiTrace trace;

  VideoBridge get bridge => importer.bridge;
  String get sourceUrl => meta.webpageUrl != null ? cleanShareUrl(meta.webpageUrl!) : url;

  Future<ImportResult> extract(ChatJsonClient llm, _Attached attached) async {
    final r = await extractRecipe(
      llm,
      _llmText(meta, attached),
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

  Future<ImportResult> captionOnly(String why) async {
    if (meta.caption.isEmpty) return ResultFailed(FailReason.videoUnavailable, why);
    stage('reading the recipe from the caption');
    return extract(importer._textClient(ai, trace), _Attached.none);
  }

  /// Downloads one file. Returns a [_Download], or the [ImportResult] that ends the import
  /// (blocked), or a String with why it failed.
  Future<Object> _download(String name, String format, String sort, int maxBytes) async {
    final String path;
    try {
      path = await bridge.download(
        url,
        processId: pid,
        name: name,
        format: format,
        sort: sort,
        maxBytes: maxBytes,
      );
    } on VideoBridgeError catch (e) {
      final msg = cleanYtdlpMessage(e.message);
      final kind = classifyYtdlpError(msg);
      if (kind is YtdlpRestricted) return importer._blocked(url, platform, kind.restriction, msg);
      return '$name download failed: $msg';
    }
    final mime = mimeForMediaPath(path);
    if (mime == null) return 'unsupported $name file: ${path.split('/').last}';
    return (path: path, mime: mime, bytes: await File(path).length());
  }

  /// Step 7: Gemini watches a small clip (plus its sound) and reads on-screen text and speech.
  Future<ImportResult> clip() async {
    final separate = meta.hasVideoOnly;
    stage('downloading the video');
    final video = await _download('video', separate ? videoOnlyFormat : muxedFormat, clipSort, maxClipBytes);
    if (video is ImportResult) return video;
    if (video is String) {
      trace.add('clip: $video; falling back to the audio');
      return audio();
    }
    final files = [video as _Download];
    if (separate && meta.hasAudioOnly) {
      stage('downloading the sound');
      final sound = await _download('audio', audioOnlyFormat, audioSort, maxAudioBytes);
      if (sound is ImportResult) return sound;
      if (sound is _Download) {
        files.add(sound);
      } else {
        trace.add('clip: $sound; sending the silent video alone');
      }
    }
    final d = meta.durationSec;
    final resolution = d != null && d <= mediumResolutionMaxSeconds ? MediaResolution.medium : MediaResolution.low;
    final attached = files.length == 2 ? _Attached.clipAndAudio : _Attached.clip;
    final r = await _send(files, resolution, clipFps, attached, 'Gemini is watching the video');
    if (r is ResultFailed && r.reason == FailReason.aiError && const {400, 413}.contains(r.httpStatus)) {
      // e.g. too many tokens for this model: the audio is much smaller.
      trace.add('clip: HTTP ${r.httpStatus} for the video; falling back to the audio');
      return audio();
    }
    return r;
  }

  /// Step 8: the smallest file with sound (audio-only, else muxed).
  Future<ImportResult> audio() async {
    stage('downloading audio');
    final a = await _download('audio', audioOrMuxedFormat, audioSort, maxAudioBytes);
    if (a is ImportResult) return a;
    if (a is String) return captionOnly(a);
    final file = a as _Download;
    final isVideo = file.mime.startsWith('video/');
    return _send(
      [file],
      isVideo ? MediaResolution.low : null,
      isVideo ? youtubeFps : null,
      isVideo ? _Attached.clip : _Attached.audio,
      'reading the recipe from the audio',
    );
  }

  /// Inline up to [maxInlineBytes] in total, else every part through the Files API (deleted after).
  Future<ImportResult> _send(
    List<_Download> files,
    MediaResolution? resolution,
    double? fps,
    _Attached attached,
    String readingStage,
  ) async {
    final total = files.fold<int>(0, (n, f) => n + f.bytes);
    if (total <= maxInlineBytes) {
      final media = [for (final f in files) InlineMedia(await File(f.path).readAsBytes(), f.mime, fps: fps)];
      stage(readingStage);
      return extract(importer._mediaClient(ai, media, resolution, trace), attached);
    }
    stage(attached == _Attached.audio ? 'uploading audio to Gemini' : 'uploading the video to Gemini');
    final api = importer._files(ai, trace);
    final uploaded = <GeminiFile>[];
    try {
      final media = <GeminiMedia>[];
      for (final f in files) {
        final u = await api.upload(f.path, f.mime, cancelToken: cancelToken);
        uploaded.add(u);
        media.add(FileMedia(u.uri, f.mime, fps: fps, sizeBytes: f.bytes));
      }
      stage(readingStage);
      return await extract(importer._mediaClient(ai, media, resolution, trace), attached);
    } on LlmError catch (e) {
      return ResultFailed(
        failReasonForAi(e.kind),
        _details('LLM error: ${e.message}', e.statusCode),
        httpStatus: e.statusCode,
      );
    } finally {
      for (final u in uploaded) {
        await api.delete(u.name);
      }
    }
  }
}
