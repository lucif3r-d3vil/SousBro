import 'dart:convert';

import 'package:dio/dio.dart';

import '../../settings/ai_settings.dart';

/// The LLM call failed (network, timeout, HTTP error or unexpected response).
/// Messages never contain the API key.
class LlmError implements Exception {
  const LlmError(this.message, {this.statusCode});
  final String message;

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

/// Throws the [LlmError] for a non-200 provider answer.
Never throwProviderError(int status, String body, String model) {
  if (status == 404) {
    throw LlmError(
      "model not found, check the model in Settings ('$model'); provider said: ${providerMessage(status, body)}",
      statusCode: status,
    );
  }
  if (status == 401 || status == 403) {
    throw LlmError(
      'the provider rejected the API key (HTTP $status): ${providerMessage(status, body)}',
      statusCode: status,
    );
  }
  if (status == 429) {
    throw LlmError('rate limit or quota reached (HTTP 429): ${providerMessage(status, body)}', statusCode: status);
  }
  throw LlmError('LLM HTTP $status: ${providerMessage(status, body)}', statusCode: status);
}

/// Dio failure -> [LlmError]. Cancellation is rethrown unchanged.
LlmError llmNetworkError(DioException e) {
  final what = switch (e.type) {
    DioExceptionType.connectionTimeout ||
    DioExceptionType.sendTimeout ||
    DioExceptionType.receiveTimeout => 'timed out',
    DioExceptionType.badCertificate => 'invalid HTTPS certificate',
    _ => 'could not reach the provider',
  };
  return LlmError('LLM request failed: $what');
}

/// Minimal client for any OpenAI-compatible chat completions API.
class LlmClient implements ChatJsonClient {
  LlmClient(this.config, {Dio? dio, this.timeout = const Duration(seconds: 60)})
    : _dio = dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 15)));

  final AiConfig config;
  final Duration timeout;
  final Dio _dio;
  bool _jsonMode = true; // turned off for good if the provider rejects response_format

  /// Send a chat request and return the reply text with code fences stripped.
  @override
  Future<String> chatJson(List<Map<String, String>> messages, {CancelToken? cancelToken}) async {
    final payload = <String, Object?>{'model': config.model, 'messages': messages, 'temperature': 0};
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
    if (status != 200) throwProviderError(status, body, config.model);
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
    try {
      return await _dio.post<String>(
        '${config.baseUrl}/chat/completions',
        data: jsonEncode(payload),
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
      throw llmNetworkError(e);
    }
  }
}
