/// Gemini's native API (generateContent + Files API), used only for video import: the
/// OpenAI-compatible endpoint takes audio as WAV only, and social video audio is m4a/webm/opus
/// (no ffmpeg on the phone to convert it). It also takes a public YouTube URL directly.
///
/// The API key goes only into the x-goog-api-key header and never into an error message.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../settings/ai_settings.dart';
import 'client.dart';

const geminiNativeBase = 'https://generativelanguage.googleapis.com/v1beta';
const geminiUploadBase = 'https://generativelanguage.googleapis.com/upload/v1beta';

/// Audio up to this size is sent inline (base64 grows it by a third; the request limit is 20 MB).
const maxInlineAudioBytes = 14 * 1024 * 1024;

/// Sample video frames sparsely: on-screen text gets seen, tokens stay close to audio-only.
const _videoFps = 0.2;

/// What the model gets besides the text: the video's audio or its YouTube link.
sealed class GeminiMedia {
  const GeminiMedia();
  Map<String, Object?> toPart();
}

class InlineMedia extends GeminiMedia {
  const InlineMedia(this.bytes, this.mimeType);
  final Uint8List bytes;
  final String mimeType;
  @override
  Map<String, Object?> toPart() => {
    'inlineData': {'mimeType': mimeType, 'data': base64Encode(bytes)},
    if (mimeType.startsWith('video/')) 'videoMetadata': {'fps': _videoFps},
  };
}

/// A file uploaded with [GeminiFiles.upload].
class FileMedia extends GeminiMedia {
  const FileMedia(this.uri, this.mimeType);
  final String uri;
  final String mimeType;
  @override
  Map<String, Object?> toPart() => {
    'fileData': {'mimeType': mimeType, 'fileUri': uri},
    if (mimeType.startsWith('video/')) 'videoMetadata': {'fps': _videoFps},
  };
}

/// A public YouTube video, read by Gemini directly (no download on the phone).
class YoutubeMedia extends GeminiMedia {
  const YoutubeMedia(this.watchUrl);
  final String watchUrl; // https://www.youtube.com/watch?v=ID
  @override
  Map<String, Object?> toPart() => {
    'fileData': {'fileUri': watchUrl},
    'videoMetadata': {'fps': _videoFps},
  };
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
    'mp4' || 'm4v' => 'video/mp4', // muxed: only offered when there's no audio-only stream
    'mov' => 'video/mov',
    '3gp' => 'video/3gpp',
    _ => null,
  };
}

String _modelId(String model) => model.trim().replaceFirst(RegExp('^models/'), '');

Options _options(String apiKey, Duration timeout, {Map<String, Object?> headers = const {}}) => Options(
  headers: {'x-goog-api-key': apiKey, ...headers},
  responseType: ResponseType.plain,
  validateStatus: (_) => true,
  sendTimeout: timeout,
  receiveTimeout: timeout,
);

/// generateContent with one media part on the first user turn. Implements the same
/// [ChatJsonClient] as the OpenAI-compatible client, so `extractRecipe` (validation and the
/// one retry) is shared. A retry sends the media again (a file URI costs nothing extra).
class GeminiNativeClient implements ChatJsonClient {
  GeminiNativeClient(this.config, {this.media, Dio? dio, this.timeout = const Duration(seconds: 180)})
    : _dio = dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 15)));

  final AiConfig config;
  final GeminiMedia? media;
  final Duration timeout;
  final Dio _dio;

  /// The request body for [messages] (public for tests).
  Map<String, Object?> buildRequest(List<Map<String, String>> messages) {
    final system = [for (final m in messages) if (m['role'] == 'system') m['content']!].join('\n\n');
    final contents = <Map<String, Object?>>[];
    var mediaAdded = false;
    for (final m in messages) {
      final role = m['role'];
      if (role == 'system') continue;
      final parts = <Map<String, Object?>>[];
      if (role == 'user' && !mediaAdded && media != null) {
        parts.add(media!.toPart()); // media before the text, as the docs recommend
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
      'generationConfig': {'temperature': 0, 'responseMimeType': 'application/json'},
    };
  }

  @override
  Future<String> chatJson(List<Map<String, String>> messages, {CancelToken? cancelToken}) async {
    final Response<String> resp;
    try {
      resp = await _dio.post<String>(
        '$geminiNativeBase/models/${_modelId(config.model)}:generateContent',
        data: jsonEncode(buildRequest(messages)),
        cancelToken: cancelToken,
        options: _options(config.apiKey, timeout, headers: {'Content-Type': 'application/json'}),
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      throw llmNetworkError(e);
    }
    final status = resp.statusCode ?? 0;
    final body = resp.data ?? '';
    if (status != 200) throwProviderError(status, body, config.model);
    final Map<Object?, Object?> data;
    try {
      data = jsonDecode(body) as Map<Object?, Object?>;
    } on Object {
      throw const LlmError('unexpected Gemini response shape');
    }
    final candidates = data['candidates'];
    if (candidates is! List || candidates.isEmpty) {
      final feedback = data['promptFeedback'];
      final reason = feedback is Map ? feedback['blockReason'] : null;
      throw LlmError(reason == null ? 'Gemini returned no answer' : 'Gemini refused the request ($reason)');
    }
    final content = (candidates.first as Map?)?['content'];
    final parts = content is Map ? content['parts'] : null;
    final text = parts is List
        ? parts.map((p) => p is Map && p['text'] is String && p['thought'] != true ? p['text'] as String : '').join()
        : '';
    if (text.trim().isEmpty) {
      final finish = (candidates.first as Map?)?['finishReason'];
      throw LlmError('Gemini reply has no text${finish == null ? '' : ' ($finish)'}');
    }
    return stripCodeFences(text);
  }
}

/// A file in Gemini's Files API. [name] is "files/abc", used to delete it.
typedef GeminiFile = ({String name, String uri});

/// Files API: upload audio too large to send inline. Files are deleted right after the
/// extraction (Google also deletes them after 48 hours).
class GeminiFiles {
  GeminiFiles(this.apiKey, {Dio? dio, this.pollInterval = const Duration(seconds: 2)})
    : _dio = dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 15)));

  final String apiKey;
  final Duration pollInterval;
  final Dio _dio;

  Future<GeminiFile> upload(String path, String mimeType, {CancelToken? cancelToken}) async {
    final file = File(path);
    final length = await file.length();
    try {
      final start = await _dio.post<String>(
        '$geminiUploadBase/files',
        data: jsonEncode({
          'file': {'display_name': 'sousbro-video-audio'},
        }),
        cancelToken: cancelToken,
        options: _options(
          apiKey,
          const Duration(seconds: 30),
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
      if (startStatus != 200) throwProviderError(startStatus, start.data ?? '', 'Files API');
      final uploadUrl = start.headers.value('x-goog-upload-url');
      if (uploadUrl == null || !uploadUrl.startsWith('https://')) {
        throw const LlmError('Gemini Files API gave no upload URL');
      }
      final done = await _dio.post<String>(
        uploadUrl,
        data: file.openRead(),
        cancelToken: cancelToken,
        options: _options(
          apiKey,
          const Duration(minutes: 5),
          headers: {
            Headers.contentLengthHeader: '$length',
            'X-Goog-Upload-Offset': '0',
            'X-Goog-Upload-Command': 'upload, finalize',
          },
        ),
      );
      final doneStatus = done.statusCode ?? 0;
      if (doneStatus != 200) throwProviderError(doneStatus, done.data ?? '', 'Files API');
      var info = _fileInfo(done.data, wrapped: true);
      final uploaded = (name: info.name, uri: info.uri);
      try {
        // Audio is usually ACTIVE at once; poll briefly when it isn't.
        for (var i = 0; info.state == 'PROCESSING' && i < 30; i++) {
          await Future<void>.delayed(pollInterval);
          if (cancelToken?.isCancelled ?? false) throw DioException.requestCancelled(requestOptions: RequestOptions(), reason: 'cancelled');
          final r = await _dio.get<String>(
            '$geminiNativeBase/${info.name}',
            cancelToken: cancelToken,
            options: _options(apiKey, const Duration(seconds: 30)),
          );
          if ((r.statusCode ?? 0) != 200) throwProviderError(r.statusCode ?? 0, r.data ?? '', 'Files API');
          info = _fileInfo(r.data, wrapped: false);
        }
        if (info.state != 'ACTIVE' && info.state != null) {
          throw LlmError('Gemini could not process the audio (${info.state})');
        }
      } on Object {
        await delete(uploaded.name);
        rethrow;
      }
      return uploaded;
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      throw llmNetworkError(e);
    }
  }

  /// Best effort: a failed delete only means Google removes it after 48 hours.
  Future<void> delete(String name) async {
    try {
      await _dio.delete<String>('$geminiNativeBase/$name', options: _options(apiKey, const Duration(seconds: 20)));
    } on Object {
      // ignore
    }
  }

  ({String name, String uri, String? state}) _fileInfo(String? body, {required bool wrapped}) {
    try {
      final data = jsonDecode(body ?? '') as Map<Object?, Object?>;
      final f = (wrapped ? data['file'] : data) as Map<Object?, Object?>;
      return (name: f['name'] as String, uri: f['uri'] as String, state: f['state'] as String?);
    } on Object {
      throw const LlmError('unexpected Gemini Files API response');
    }
  }
}
