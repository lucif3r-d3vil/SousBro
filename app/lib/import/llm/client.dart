import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:dio/dio.dart';

import '../../settings/ai_settings.dart';
import 'trace.dart';

/// What kind of failure an [LlmError] is, so the app can say what actually went wrong.
enum LlmErrorKind {
  /// The provider answered with an HTTP error ([LlmError.statusCode] is set).
  http,

  /// No answer: connection refused, reset or closed, DNS, TLS.
  network,

  /// The provider didn't answer (or accept the upload) in time.
  timeout,

  /// Uploading media to the provider (Gemini Files API) failed.
  upload,

  /// An answer came back but it wasn't usable.
  response,
}

/// The LLM call failed (network, timeout, HTTP error or unexpected response).
/// Messages never contain the API key.
class LlmError implements Exception {
  const LlmError(
    this.message, {
    this.statusCode,
    this.kind = LlmErrorKind.response,
    this.dropped = false,
    this.retryAfter,
  });
  final String message;
  final LlmErrorKind kind;

  /// The provider's Retry-After, when it sent one.
  final Duration? retryAfter;

  /// The connection was aborted or reset partway (worth one automatic retry).
  final bool dropped;

  /// The provider's HTTP status, when there was one.
  final int? statusCode;
  @override
  String toString() => message;
}

final _fenceRe = RegExp(r'^```[a-zA-Z]*\s*([\s\S]*?)\s*```$');

/// Remove ```json fences and any chatter around a single JSON object.
String stripCodeFences(String input) {
  var text = input.trim();
  final fenced = _fenceRe.firstMatch(text);
  if (fenced != null) text = fenced[1]!.trim();
  if (!text.startsWith('{') && text.contains('{') && text.contains('}')) {
    text = text.substring(text.indexOf('{'), text.lastIndexOf('}') + 1);
  }
  return text;
}

/// Best-effort error message from an OpenAI-style (or Gemini list-wrapped) error body.
String providerMessage(int status, String body) {
  Object? data;
  try {
    data = jsonDecode(body);
  } on FormatException {
    final text = body.length > 300 ? body.substring(0, 300) : body;
    return text.isEmpty ? 'HTTP $status' : text;
  }
  if (data is List && data.isNotEmpty) data = data.first;
  final error = data is Map ? data['error'] : null;
  final msg = (error is Map && error['message'] is String) ? error['message'] as String : '${error ?? data}';
  return msg.length > 300 ? msg.substring(0, 300) : msg;
}

/// Sends chat messages (system/user/assistant) and returns the reply text, fences stripped.
/// [LlmClient] (OpenAI-compatible) and `GeminiNativeClient` (video media) implement it.
abstract interface class ChatJsonClient {
  Future<String> chatJson(List<Map<String, String>> messages, {CancelToken? cancelToken});
}

/// A Retry-After header: delay-seconds or an HTTP date. Null when absent or unreadable.
Duration? parseRetryAfter(String? value, {DateTime? now}) {
  if (value == null || value.trim().isEmpty) return null;
  final secs = int.tryParse(value.trim());
  if (secs != null) return secs < 0 ? null : Duration(seconds: secs);
  try {
    final at = HttpDate.parse(value.trim());
    final d = at.difference(now ?? DateTime.now().toUtc());
    return d.isNegative ? Duration.zero : d;
  } on Exception {
    return null; // HttpException / FormatException: not a date we can use
  }
}

/// Throws the [LlmError] for a non-200 provider answer.
Never throwProviderError(int status, String body, String model, {Duration? retryAfter}) {
  const http = LlmErrorKind.http;
  if (status == 404) {
    throw LlmError(
      "model not found, check the model in Settings ('$model'); provider said: ${providerMessage(status, body)}",
      statusCode: status,
      kind: http,
    );
  }
  if (status == 401 || status == 403) {
    throw LlmError(
      'the provider rejected the API key (HTTP $status): ${providerMessage(status, body)}',
      statusCode: status,
      kind: http,
    );
  }
  if (status == 429) {
    throw LlmError(
      'rate limit or quota reached (HTTP 429): ${providerMessage(status, body)}',
      statusCode: status,
      kind: http,
      retryAfter: retryAfter,
    );
  }
  throw LlmError(
    'LLM HTTP $status: ${providerMessage(status, body)}',
    statusCode: status,
    kind: http,
    retryAfter: retryAfter,
  );
}

/// The underlying cause of a dio failure, URLs redacted ("HttpException: Connection closed
/// before full header was received").
String dioCause(DioException e) {
  final inner = e.error;
  final text = inner != null
      ? '${inner.runtimeType}: ${inner is Exception || inner is Error ? _short(inner) : inner}'
      : (e.message ?? '');
  return scrubUrls(text.isEmpty ? e.type.name : '${e.type.name}, $text');
}

String _short(Object o) {
  final s = o.toString();
  return s.length > 300 ? '${s.substring(0, 300)}…' : s;
}

/// True when a request died because the connection was aborted, reset or closed early, as when
/// Android cuts a backgrounded app's network ("Software caused connection abort", errno 103).
/// Timeouts, HTTP errors and cancels are not drops.
bool isConnectionDrop(Object e) {
  if (e is DioException) {
    if (e.type != DioExceptionType.connectionError && e.type != DioExceptionType.unknown) return false;
    return isConnectionDrop(e.error ?? e.message ?? '');
  }
  final s = e.toString().toLowerCase();
  return const [
    'connection abort',
    'connection reset',
    'connection closed',
    'broken pipe',
    'errno = 103',
    'errno = 104',
    'errno = 32',
  ].any(s.contains);
}

/// Any other exception thrown during a request (not a Dio one) -> a network [LlmError].
LlmError llmUnexpectedError(Object e, {String what = 'LLM request'}) {
  final cause = scrubUrls('${e.runtimeType}: ${_short(e)}');
  return LlmError(
    '$what failed: could not reach the provider ($cause)',
    kind: LlmErrorKind.network,
    dropped: isConnectionDrop(e),
  );
}

/// Dio failure -> [LlmError] (timeout vs network, with the cause). Cancellation is rethrown
/// unchanged by callers.
LlmError llmNetworkError(DioException e, {String what = 'LLM request'}) {
  final cause = dioCause(e);
  return switch (e.type) {
    DioExceptionType.connectionTimeout => LlmError('$what timed out connecting ($cause)', kind: LlmErrorKind.timeout),
    DioExceptionType.sendTimeout => LlmError('$what timed out sending ($cause)', kind: LlmErrorKind.timeout),
    DioExceptionType.receiveTimeout => LlmError(
      '$what timed out waiting for the answer ($cause)',
      kind: LlmErrorKind.timeout,
    ),
    DioExceptionType.badCertificate => LlmError('$what failed: invalid HTTPS certificate', kind: LlmErrorKind.network),
    _ => LlmError(
      '$what failed: could not reach the provider ($cause)',
      kind: LlmErrorKind.network,
      dropped: isConnectionDrop(e),
    ),
  };
}

/// Minimal client for any OpenAI-compatible chat completions API.
class LlmClient implements ChatJsonClient {
  LlmClient(
    this.config, {
    Dio? dio,
    this.timeout = const Duration(seconds: 60),
    AiTrace? trace,
    this.mediaParts = const [],
    this.mediaNote = '',
    this.extraBody = const {},
  }) : trace = trace ?? AiTrace(secrets: [config.apiKey]),
       _dio = dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 15)));

  final AiConfig config;

  /// Every call: the request line before it is sent, then its result or failure.
  final AiTrace trace;

  /// Content parts put before the text of the first user message (OpenRouter `video_url`).
  final List<Map<String, Object?>> mediaParts;

  /// What [mediaParts] hold, for the trace (never the bytes).
  final String mediaNote;

  /// More top-level request fields (OpenRouter `provider` routing).
  final Map<String, Object?> extraBody;
  final Duration timeout;
  final Dio _dio;
  bool _jsonMode = true; // turned off for good if the provider rejects response_format

  /// Send a chat request and return the reply text with code fences stripped.
  @override
  Future<String> chatJson(List<Map<String, String>> messages, {CancelToken? cancelToken}) async {
    var mediaAdded = false;
    final payload = <String, Object?>{
      'model': config.model,
      'messages': [
        for (final m in messages)
          if (mediaParts.isNotEmpty && !mediaAdded && m['role'] == 'user' && (mediaAdded = true))
            {
              'role': 'user',
              'content': [
                ...mediaParts,
                {'type': 'text', 'text': m['content']},
              ],
            }
          else
            m,
      ],
      'temperature': 0,
      ...extraBody,
    };
    if (_jsonMode) payload['response_format'] = {'type': 'json_object'};
    var resp = await _post(payload, cancelToken);
    if (resp.statusCode == 400 && payload.containsKey('response_format')) {
      // Provider doesn't support JSON mode: fall back to prompt-only JSON.
      _jsonMode = false;
      payload.remove('response_format');
      resp = await _post(payload, cancelToken);
    }
    final status = resp.statusCode ?? 0;
    final body = resp.data ?? '';
    if (status != 200) {
      throwProviderError(status, body, config.model, retryAfter: parseRetryAfter(resp.headers.value('retry-after')));
    }
    Object? content;
    try {
      final data = jsonDecode(body);
      content = ((data as Map)['choices'] as List)[0]['message']['content'];
    } on Object {
      throw const LlmError('unexpected LLM response shape');
    }
    if (content is! String) throw const LlmError('LLM reply has no text content');
    return stripCodeFences(content);
  }

  Future<Response<String>> _post(Map<String, Object?> payload, CancelToken? cancelToken) async {
    final url = '${config.baseUrl}/chat/completions';
    final data = jsonEncode(payload);
    trace.add(
      'chat POST $url model=${config.model}${mediaNote.isEmpty ? '' : ' parts=[$mediaNote]'} payload=${formatBytes(data.length)}'
      '${payload.containsKey('response_format') ? ' json-mode' : ''} timeout=${timeout.inSeconds}s',
    );
    final clock = Stopwatch()..start();
    final Response<String> resp;
    try {
      resp = await _dio.post<String>(
        url,
        data: data,
        cancelToken: cancelToken,
        options: Options(
          headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${config.apiKey}'},
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
          receiveTimeout: timeout,
          sendTimeout: timeout,
        ),
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      trace.add('chat failed after ${formatElapsed(clock.elapsed)}: ${dioCause(e)}');
      throw llmNetworkError(e);
    } on Object catch (e) {
      trace.add('chat failed after ${formatElapsed(clock.elapsed)}: ${e.runtimeType}: $e');
      throw llmUnexpectedError(e);
    }
    final status = resp.statusCode ?? 0;
    trace.add(
      'chat -> HTTP $status in ${formatElapsed(clock.elapsed)}'
      '${status == 200 ? '' : ': ${providerMessage(status, resp.data ?? '')}'}',
    );
    return resp;
  }
}
