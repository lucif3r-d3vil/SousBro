import 'dart:convert';

import 'package:dio/dio.dart';

import 'client.dart';
import 'gemini.dart';

const openRouterModelsUrl = 'https://openrouter.ai/api/v1/models';

/// One entry of OpenRouter's Models API.
class OpenRouterModel {
  const OpenRouterModel({required this.id, this.inputModalities = const [], this.promptPrice, this.completionPrice});

  final String id;
  final List<String> inputModalities;

  /// USD per token, as OpenRouter reports it (null when it doesn't).
  final double? promptPrice;
  final double? completionPrice;

  bool get takesVideo => inputModalities.contains('video');

  /// Free to use: a ":free" model, or one with zero prompt and completion prices. Only these
  /// are used by automatic fallbacks unless paid fallbacks are allowed in Settings.
  bool get isFree => id.endsWith(':free') || (promptPrice == 0 && completionPrice == 0);

  /// Gemini on OpenRouter: base64 video goes to Vertex, YouTube links to AI Studio (OpenRouter docs).
  bool get isGoogle => id.startsWith('google/');

  factory OpenRouterModel.fromJson(Map<String, Object?> j) {
    final arch = j['architecture'];
    final pricing = j['pricing'];
    double? price(String k) => pricing is Map ? double.tryParse('${pricing[k]}') : null;
    return OpenRouterModel(
      id: j['id']! as String,
      inputModalities: arch is Map && arch['input_modalities'] is List
          ? [for (final m in arch['input_modalities'] as List) '$m']
          : const [],
      promptPrice: price('prompt'),
      completionPrice: price('completion'),
    );
  }
}

/// OpenRouter's models (all, or only those that take video input). Throws [LlmError].
Future<List<OpenRouterModel>> fetchOpenRouterModels(Dio dio, {bool videoOnly = false, CancelToken? cancelToken}) async {
  final Response<String> r;
  try {
    r = await dio.get<String>(
      openRouterModelsUrl,
      queryParameters: {if (videoOnly) 'input_modalities': 'video'},
      cancelToken: cancelToken,
      options: Options(responseType: ResponseType.plain, validateStatus: (_) => true),
    );
  } on DioException catch (e) {
    if (e.type == DioExceptionType.cancel) rethrow;
    throw llmNetworkError(e, what: 'OpenRouter model list');
  }
  if (r.statusCode != 200) throwProviderError(r.statusCode ?? 0, r.data ?? '', 'models');
  try {
    final data = (jsonDecode(r.data ?? '') as Map)['data'] as List;
    return [
      for (final m in data)
        if (m is Map && m['id'] is String) OpenRouterModel.fromJson(m.cast<String, Object?>()),
    ];
  } on Object {
    throw const LlmError('unexpected OpenRouter model list');
  }
}

/// The Gemini models this key can call generateContent on (ids without "models/"). Throws [LlmError].
Future<Set<String>> fetchGeminiModels(Dio dio, String apiKey) async {
  final ids = <String>{};
  String? page;
  for (var i = 0; i < 10; i++) {
    final Response<String> r;
    try {
      r = await dio.get<String>(
        '$geminiNativeBase/models',
        queryParameters: {'pageSize': 1000, 'pageToken': ?page},
        options: Options(
          headers: {'x-goog-api-key': apiKey},
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
        ),
      );
    } on DioException catch (e) {
      throw llmNetworkError(e, what: 'Gemini model list');
    }
    if (r.statusCode != 200) throwProviderError(r.statusCode ?? 0, r.data ?? '', 'models');
    final data = jsonDecode(r.data ?? '{}') as Map;
    for (final m in data['models'] as List? ?? const []) {
      if (m is! Map) continue;
      final methods = m['supportedGenerationMethods'];
      if (methods is List && methods.contains('generateContent') && m['name'] is String) {
        ids.add((m['name'] as String).replaceFirst('models/', ''));
      }
    }
    page = data['nextPageToken'] as String?;
    if (page == null || page.isEmpty) break;
  }
  return ids;
}
