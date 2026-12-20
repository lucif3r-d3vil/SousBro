/// Gemini's native API (generateContent + Files API), used only for video import: the
/// OpenAI-compatible endpoint takes neither video nor m4a/webm/opus audio (no ffmpeg on the
/// phone to convert it). It also takes a public YouTube URL directly.
///
/// The API key goes only into the x-goog-api-key header and never into an error message.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../settings/ai_settings.dart';
import 'client.dart';
import 'trace.dart';

const geminiNativeBase = 'https://generativelanguage.googleapis.com/v1beta';
const geminiUploadBase = 'https://generativelanguage.googleapis.com/upload/v1beta';

/// Media up to this many bytes in total is sent inline (base64 grows it by a third; the request
/// limit is 20 MB). Anything larger goes through the Files API.
const maxInlineBytes = 10 * 1024 * 1024;

/// Frames per second Gemini samples from a YouTube link (sparse: tokens stay low).
const youtubeFps = 0.2;

/// Frames per second for a downloaded clip: on-screen text cards often show for 2-3 seconds.
const clipFps = 1.0;

/// How finely Gemini looks at each frame (generationConfig.mediaResolution).
enum MediaResolution {
  low('MEDIA_RESOLUTION_LOW'),
  medium('MEDIA_RESOLUTION_MEDIUM');

  const MediaResolution(this.api);
  final String api;
}

/// Separate, generous timeouts: an upload on a slow phone connection and a long generation
/// are different waits.
class GeminiTimeouts {
  const GeminiTimeouts({
    this.connect = const Duration(seconds: 20),
    this.generateSend = const Duration(minutes: 5),
    this.generateWait = const Duration(minutes: 5),
    this.uploadStart = const Duration(seconds: 30),
    this.uploadSend = const Duration(minutes: 10),
    this.uploadFinalize = const Duration(minutes: 2),
    this.poll = const Duration(seconds: 30),
    this.processing = const Duration(minutes: 3),
  });

  final Duration connect;

  /// Sending a generateContent request (inline media can be ~13 MB).
  final Duration generateSend;

  /// Waiting for the generated answer (dio's receive timeout covers the wait for headers).
  final Duration generateWait;
  final Duration uploadStart;

  /// Sending the file bytes to the Files API.
  final Duration uploadSend;
  final Duration uploadFinalize;
  final Duration poll;

  /// Total time to wait for an uploaded file to become ACTIVE.
  final Duration processing;
}

/// What the model gets besides the text: a downloaded clip, its audio, or a YouTube link.
sealed class GeminiMedia {
  const GeminiMedia();
  Map<String, Object?> toPart();

  /// One line for the trace: type, size, where. Never the bytes; URLs are redacted by the trace.
  String describe();
}

Map<String, Object?> _videoMeta(String mimeType, double? fps) => {
  if (fps != null && mimeType.startsWith('video/')) 'videoMetadata': {'fps': fps},
};

class InlineMedia extends GeminiMedia {
  const InlineMedia(this.bytes, this.mimeType, {this.fps});
  final Uint8List bytes;
  final String mimeType;
  final double? fps;
  @override
  Map<String, Object?> toPart() => {
    'inlineData': {'mimeType': mimeType, 'data': base64Encode(bytes)},
    ..._videoMeta(mimeType, fps),
  };
  @override
  String describe() => '$mimeType ${formatBytes(bytes.length)} inline${fps == null ? '' : ' fps=$fps'}';
}

/// A file uploaded with [GeminiFiles.upload].
class FileMedia extends GeminiMedia {
  const FileMedia(this.uri, this.mimeType, {this.fps, this.sizeBytes});
  final String uri;
  final String mimeType;
  final double? fps;
  final int? sizeBytes;
  @override
  Map<String, Object?> toPart() => {
    'fileData': {'mimeType': mimeType, 'fileUri': uri},
    ..._videoMeta(mimeType, fps),
  };
  @override
  String describe() =>
      '$mimeType file $uri${sizeBytes == null ? '' : ' (${formatBytes(sizeBytes!)})'}${fps == null ? '' : ' fps=$fps'}';
}

/// A public YouTube video, read by Gemini directly (no download on the phone).
class YoutubeMedia extends GeminiMedia {
  const YoutubeMedia(this.watchUrl);
  final String watchUrl; // https://www.youtube.com/watch?v=ID
  @override
  Map<String, Object?> toPart() => {
    'fileData': {'fileUri': watchUrl},
    'videoMetadata': {'fps': youtubeFps},
  };
  @override
  String describe() => 'YouTube link $watchUrl fps=$youtubeFps';
}

/// MIME type for a downloaded file, from its extension. Null when Gemini won't take it.
String? mimeForMediaPath(String path) {
  final ext = path.split('.').last.toLowerCase();
  return switch (ext) {
    'm4a' => 'audio/m4a',
    'aac' => 'audio/aac',
    'mp3' => 'audio/mp3',
    'opus' => 'audio/opus',
    'ogg' || 'oga' => 'audio/ogg',
    'webm' || 'weba' => 'audio/webm',
    'wav' => 'audio/wav',
    'flac' => 'audio/flac',
    'mp4' || 'm4v' => 'video/mp4', // a video-only DASH stream or a muxed file
    'mov' => 'video/mov',
    '3gp' => 'video/3gpp',
    _ => null,
  };
}

String _modelId(String model) => model.trim().replaceFirst(RegExp('^models/'), '');

Options _options(
  String apiKey, {
  required Duration send,
  required Duration wait,
  Map<String, Object?> headers = const {},
}) => Options(
  headers: {'x-goog-api-key': apiKey, ...headers},
  responseType: ResponseType.plain,
  validateStatus: (_) => true,
  sendTimeout: send,
  receiveTimeout: wait,
);

/// A 400 that complains about mediaResolution (a model that doesn't take MEDIUM).
bool _rejectsResolution(int status, String body) {
  if (status != 400) return false;
  final b = body.toLowerCase();
  return b.contains('media_resolution') || b.contains('mediaresolution');
}

/// generateContent with media parts on the first user turn. Implements the same
/// [ChatJsonClient] as the OpenAI-compatible client, so `extractRecipe` (validation and the
/// one retry) is shared. A retry sends the media again (a file URI costs nothing extra).
class GeminiNativeClient implements ChatJsonClient {
  GeminiNativeClient(
    this.config, {
    this.media = const [],
    this.requestedResolution,
    Dio? dio,
    this.timeouts = const GeminiTimeouts(),
    AiTrace? trace,
  }) : trace = trace ?? AiTrace(secrets: [config.apiKey]),
       _dio = dio ?? Dio(BaseOptions(connectTimeout: timeouts.connect));

  final AiConfig config;
  final List<GeminiMedia> media;
  final GeminiTimeouts timeouts;
  final AiTrace trace;
  final Dio _dio;

  /// What the caller asked for; [resolution] is what the next request uses.
  final MediaResolution? requestedResolution;
  late MediaResolution? _resolution = requestedResolution;

  /// The resolution the next request asks for (drops to LOW if a model rejects MEDIUM).
  MediaResolution? get resolution => _resolution;

  /// The request body for [messages] (public for tests).
  Map<String, Object?> buildRequest(List<Map<String, String>> messages) {
    final system = [
      for (final m in messages)
        if (m['role'] == 'system') m['content']!,
    ].join('\n\n');
    final contents = <Map<String, Object?>>[];
    var mediaAdded = false;
    for (final m in messages) {
      final role = m['role'];
      if (role == 'system') continue;
      final parts = <Map<String, Object?>>[];
      if (role == 'user' && !mediaAdded) {
        parts.addAll(media.map((m) => m.toPart())); // media before the text, as the docs recommend
        mediaAdded = true;
      }
      parts.add({'text': m['content']});
      contents.add({'role': role == 'assistant' ? 'model' : 'user', 'parts': parts});
    }
    return {
      if (system.isNotEmpty)
        'systemInstruction': {
          'parts': [
            {'text': system},
          ],
        },
      'contents': contents,
      'generationConfig': {
        'temperature': 0,
        'responseMimeType': 'application/json',
        if (_resolution != null) 'mediaResolution': _resolution!.api,
      },
    };
  }

  @override
  Future<String> chatJson(List<Map<String, String>> messages, {CancelToken? cancelToken}) async {
    var (status, body) = await _generate(messages, cancelToken);
    if (_resolution == MediaResolution.medium && _rejectsResolution(status, body)) {
      trace.add('generate: the model rejected MEDIA_RESOLUTION_MEDIUM, retrying once with LOW');
      _resolution = MediaResolution.low;
      (status, body) = await _generate(messages, cancelToken);
    }
    if (status != 200) throwProviderError(status, body, config.model);
    final Map<Object?, Object?> data;
    try {
      data = jsonDecode(body) as Map<Object?, Object?>;
    } on Object {
      trace.add('generate: HTTP 200 but the body is not JSON');
      throw const LlmError('unexpected Gemini response shape');
    }
    final candidates = data['candidates'];
    if (candidates is! List || candidates.isEmpty) {
      final feedback = data['promptFeedback'];
      final reason = feedback is Map ? feedback['blockReason'] : null;
      trace.add('generate: no candidates${reason == null ? '' : ' (blockReason $reason)'}');
      throw LlmError(reason == null ? 'Gemini returned no answer' : 'Gemini refused the request ($reason)');
    }
    final content = (candidates.first as Map?)?['content'];
    final parts = content is Map ? content['parts'] : null;
    final text = parts is List
        ? parts.map((p) => p is Map && p['text'] is String && p['thought'] != true ? p['text'] as String : '').join()
        : '';
    if (text.trim().isEmpty) {
      final finish = (candidates.first as Map?)?['finishReason'];
      trace.add('generate: answer has no text${finish == null ? '' : ' (finishReason $finish)'}');
      throw LlmError('Gemini reply has no text${finish == null ? '' : ' ($finish)'}');
    }
    return stripCodeFences(text);
  }

  Future<(int, String)> _generate(List<Map<String, String>> messages, CancelToken? cancelToken) async {
    final url = '$geminiNativeBase/models/${_modelId(config.model)}:generateContent';
    final payload = jsonEncode(buildRequest(messages));
    final textChars = messages.where((m) => m['role'] != 'system').fold<int>(0, (n, m) => n + m['content']!.length);
    trace.add(
      'generate POST $url model=${_modelId(config.model)} '
      'parts=[${[...media.map((m) => m.describe()), 'text $textChars chars'].join('; ')}] '
      'mediaResolution=${_resolution?.api ?? 'default'} payload=${formatBytes(payload.length)} '
      'timeouts send=${timeouts.generateSend.inSeconds}s wait=${timeouts.generateWait.inSeconds}s',
    );
    final clock = Stopwatch()..start();
    Response<String>? resp;
    for (var attempt = 1; resp == null; attempt++) {
      try {
        resp = await _dio.post<String>(
          url,
          data: payload,
          cancelToken: cancelToken,
          options: _options(
            config.apiKey,
            send: timeouts.generateSend,
            wait: timeouts.generateWait,
            headers: {'Content-Type': 'application/json'},
          ),
        );
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        trace.add('generate failed after ${formatElapsed(clock.elapsed)}: ${dioCause(e)}');
        final error = llmNetworkError(e, what: 'Gemini request');
        if (!error.dropped || attempt > 1) throw error;
      } on Object catch (e) {
        // Anything else (a raw SocketException, ...) is traced too, never lost.
        trace.add('generate failed after ${formatElapsed(clock.elapsed)}: ${e.runtimeType}: $e');
        final error = llmUnexpectedError(e, what: 'Gemini request');
        if (!error.dropped || attempt > 1) throw error;
      }
      if (resp == null) {
        trace.add('generate: the connection dropped, retrying once');
        clock.reset();
      }
    }
    final status = resp.statusCode ?? 0;
    final body = resp.data ?? '';
    trace.add(
      'generate -> HTTP $status in ${formatElapsed(clock.elapsed)}'
      '${status == 200 ? '' : ': ${providerMessage(status, body)}'}',
    );
    return (status, body);
  }
}

/// A file in Gemini's Files API. [name] is "files/abc", used to delete it.
typedef GeminiFile = ({String name, String uri});

/// Files API: upload media too large to send inline. Files are deleted right after the
/// extraction (Google also deletes them after 48 hours).
class GeminiFiles {
  GeminiFiles(
    this.apiKey, {
    Dio? dio,
    this.pollInterval = const Duration(seconds: 2),
    this.timeouts = const GeminiTimeouts(),
    AiTrace? trace,
  }) : trace = trace ?? AiTrace(secrets: [apiKey]),
       _dio = dio ?? Dio(BaseOptions(connectTimeout: timeouts.connect));

  final String apiKey;
  final Duration pollInterval;
  final GeminiTimeouts timeouts;
  final AiTrace trace;
  final Dio _dio;

  /// Uploads [path] and waits until Gemini has processed it. Failures are [LlmErrorKind.upload]
  /// (key and quota errors stay [LlmErrorKind.http], so the app points at Settings).
  /// A dropped connection (abort/reset) starts the upload again once, from the beginning.
  Future<GeminiFile> upload(String path, String mimeType, {CancelToken? cancelToken}) async {
    try {
      return await _uploadOnce(path, mimeType, cancelToken);
    } on LlmError catch (e) {
      if (!e.dropped) rethrow;
      trace.add('upload: the connection dropped, retrying once from the start');
      return _uploadOnce(path, mimeType, cancelToken);
    }
  }

  Future<GeminiFile> _uploadOnce(String path, String mimeType, CancelToken? cancelToken) async {
    final file = File(path);
    final length = await file.length();
    var phase = 'starting the upload';
    final clock = Stopwatch()..start();

    Never fail(int status, String body) {
      trace.add('upload ($phase) -> HTTP $status in ${formatElapsed(clock.elapsed)}: ${providerMessage(status, body)}');
      if (const {401, 403, 429}.contains(status)) throwProviderError(status, body, 'Files API');
      throw LlmError(
        'upload to Gemini failed while $phase: HTTP $status: ${providerMessage(status, body)}',
        statusCode: status,
        kind: LlmErrorKind.upload,
      );
    }

    try {
      trace.add('upload start POST $geminiUploadBase/files $mimeType ${formatBytes(length)}');
      final start = await _dio.post<String>(
        '$geminiUploadBase/files',
        data: jsonEncode({
          'file': {'display_name': 'sousbro-video-import'},
        }),
        cancelToken: cancelToken,
        options: _options(
          apiKey,
          send: timeouts.uploadStart,
          wait: timeouts.uploadStart,
          headers: {
            'X-Goog-Upload-Protocol': 'resumable',
            'X-Goog-Upload-Command': 'start',
            'X-Goog-Upload-Header-Content-Length': '$length',
            'X-Goog-Upload-Header-Content-Type': mimeType,
            'Content-Type': 'application/json',
          },
        ),
      );
      final startStatus = start.statusCode ?? 0;
      if (startStatus != 200) fail(startStatus, start.data ?? '');
      final uploadUrl = start.headers.value('x-goog-upload-url');
      if (uploadUrl == null || !uploadUrl.startsWith('https://')) {
        trace.add('upload start: no upload URL in the answer');
        throw const LlmError('upload to Gemini failed: the Files API gave no upload URL', kind: LlmErrorKind.upload);
      }
      phase = 'sending the file';
      clock.reset();
      trace.add(
        'upload bytes POST $uploadUrl ${formatBytes(length)} '
        'timeouts send=${timeouts.uploadSend.inSeconds}s wait=${timeouts.uploadFinalize.inSeconds}s',
      );
      final done = await _dio.post<String>(
        uploadUrl,
        data: file.openRead(),
        cancelToken: cancelToken,
        options: _options(
          apiKey,
          send: timeouts.uploadSend,
          wait: timeouts.uploadFinalize,
          headers: {
            Headers.contentLengthHeader: '$length',
            'X-Goog-Upload-Offset': '0',
            'X-Goog-Upload-Command': 'upload, finalize',
          },
        ),
      );
      final doneStatus = done.statusCode ?? 0;
      if (doneStatus != 200) fail(doneStatus, done.data ?? '');
      var info = _fileInfo(done.data, wrapped: true);
      trace.add('upload bytes -> HTTP 200 in ${formatElapsed(clock.elapsed)}, ${info.name} state=${info.state}');
      final uploaded = (name: info.name, uri: info.uri);
      phase = 'waiting for Gemini to process the file';
      clock.reset();
      try {
        // Audio is usually ACTIVE at once; video takes a few seconds to a minute.
        while (info.state == 'PROCESSING' && clock.elapsed < timeouts.processing) {
          await Future<void>.delayed(pollInterval);
          if (cancelToken?.isCancelled ?? false) {
            throw DioException.requestCancelled(requestOptions: RequestOptions(), reason: 'cancelled');
          }
          final r = await _dio.get<String>(
            '$geminiNativeBase/${info.name}',
            cancelToken: cancelToken,
            options: _options(apiKey, send: timeouts.poll, wait: timeouts.poll),
          );
          if ((r.statusCode ?? 0) != 200) fail(r.statusCode ?? 0, r.data ?? '');
          info = _fileInfo(r.data, wrapped: false);
        }
        trace.add('upload processing: state=${info.state} after ${formatElapsed(clock.elapsed)}');
        if (info.state == 'PROCESSING') {
          throw LlmError(
            'upload to Gemini failed: the file was still processing after ${timeouts.processing.inSeconds}s',
            kind: LlmErrorKind.upload,
          );
        }
        if (info.state != 'ACTIVE' && info.state != null) {
          throw LlmError(
            'upload to Gemini failed: Gemini could not process the file (${info.state})',
            kind: LlmErrorKind.upload,
          );
        }
      } on Object {
        await delete(uploaded.name);
        rethrow;
      }
      return uploaded;
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      trace.add('upload ($phase) failed after ${formatElapsed(clock.elapsed)}: ${dioCause(e)}');
      final net = llmNetworkError(e, what: 'upload to Gemini ($phase)');
      throw LlmError(net.message, kind: LlmErrorKind.upload, dropped: net.dropped);
    } on LlmError {
      rethrow;
    } on Object catch (e) {
      // Anything else (a raw SocketException, a file error, ...) is traced too, never lost.
      trace.add('upload ($phase) failed after ${formatElapsed(clock.elapsed)}: ${e.runtimeType}: $e');
      final net = llmUnexpectedError(e, what: 'upload to Gemini ($phase)');
      throw LlmError(net.message, kind: LlmErrorKind.upload, dropped: net.dropped);
    }
  }

  /// Best effort: a failed delete only means Google removes it after 48 hours.
  Future<void> delete(String name) async {
    try {
      final r = await _dio.delete<String>(
        '$geminiNativeBase/$name',
        options: _options(apiKey, send: timeouts.poll, wait: timeouts.poll),
      );
      trace.add('delete $name -> HTTP ${r.statusCode}');
    } on Object catch (e) {
      trace.add('delete $name failed (Google removes it after 48 hours): ${e.runtimeType}');
    }
  }

  ({String name, String uri, String? state}) _fileInfo(String? body, {required bool wrapped}) {
    try {
      final data = jsonDecode(body ?? '') as Map<Object?, Object?>;
      final f = (wrapped ? data['file'] : data) as Map<Object?, Object?>;
      return (name: f['name'] as String, uri: f['uri'] as String, state: f['state'] as String?);
    } on Object {
      throw const LlmError('upload to Gemini failed: unexpected Files API response', kind: LlmErrorKind.upload);
    }
  }
}
