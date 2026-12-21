import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where to get a free Gemini key. Shown wherever the app asks for a key.
const freeKeyUrl = 'https://aistudio.google.com/apikey';

/// OpenAI-compatible AI providers the user can pick. Keys are stored per provider.
enum AiProvider {
  gemini(
    label: 'Gemini',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    defaultModel: 'gemini-3.5-flash-lite',
    modelHint: 'Default: gemini-3.5-flash-lite',
  ),
  openRouter(
    label: 'OpenRouter',
    baseUrl: 'https://openrouter.ai/api/v1',
    defaultModel: null,
    modelHint: 'Pick a model at openrouter.ai/models (models ending in :free cost nothing)',
  ),
  custom(label: 'Custom', baseUrl: null, defaultModel: null, modelHint: 'The model name your provider expects');

  const AiProvider({required this.label, required this.baseUrl, required this.defaultModel, required this.modelHint});

  final String label;

  /// Fixed base URL, or null when the user enters it (custom).
  final String? baseUrl;
  final String? defaultModel;
  final String modelHint;

  static AiProvider fromName(String? name) =>
      AiProvider.values.firstWhere((p) => p.name == name, orElse: () => AiProvider.gemini);
}

/// Non-secret AI settings (provider, base URL, model). The key is never part of this.
class AiSettings {
  const AiSettings({required this.provider, required this.baseUrl, required this.model});

  final AiProvider provider;
  final String baseUrl; // '' when custom and not set yet
  final String model; // '' when not set

  /// Null when usable, else what's missing (for people).
  String? get problem {
    if (validateBaseUrl(baseUrl) case final err?) return err;
    if (model.trim().isEmpty) return 'Enter a model name.';
    return null;
  }
}

/// HTTPS only: the key must never travel in cleartext.
String? validateBaseUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.host.isEmpty || !uri.hasScheme) return 'Enter a URL like https://api.example.com/v1';
  if (uri.scheme != 'https') return 'The base URL must start with https://';
  return null;
}

String normalizeBaseUrl(String url) => url.trim().replaceAll(RegExp(r'/+$'), '');

/// Reads and writes [AiSettings] in shared_preferences.
class AiSettingsStore {
  AiSettingsStore(this._prefs);
  final SharedPreferences _prefs;

  static const _providerKey = 'ai_provider';
  static const _autoTranslateKey = 'auto_translate_language';
  static const _autoIntrosKey = 'auto_write_intros';
  static const _customBaseUrlKey = 'ai_custom_base_url';
  static String _modelKey(AiProvider p) => 'ai_model_${p.name}';

  AiSettings load([AiProvider? provider]) {
    final p = provider ?? AiProvider.fromName(_prefs.getString(_providerKey));
    return AiSettings(
      provider: p,
      baseUrl: p.baseUrl ?? _prefs.getString(_customBaseUrlKey) ?? '',
      model: _prefs.getString(_modelKey(p)) ?? p.defaultModel ?? '',
    );
  }

  /// Like [load], but re-reads shared_preferences first. Each Flutter engine (the app, the
  /// import worker) keeps its own cached copy, so a change saved in one is only seen by the
  /// other after a reload. Use this wherever settings decide an import.
  Future<AiSettings> loadFresh([AiProvider? provider]) async {
    await _prefs.reload();
    return load(provider);
  }

  static const _fallbackOrderKey = 'ai_fallback_order';
  static const _geminiFallbackModelsKey = 'ai_gemini_fallback_models';
  static const _geminiAvailableKey = 'ai_gemini_available_models';
  static const _allowPaidKey = 'ai_allow_paid_fallbacks';

  /// Gemini models tried after the user's own, by default (checked against the key in Settings).
  static const defaultGeminiFallbackModels = ['gemini-flash-latest', 'gemini-flash-lite-latest'];

  /// Providers tried after the selected one, in order (only those with a stored key are used).
  List<AiProvider> get fallbackOrder {
    final names = _prefs.getStringList(_fallbackOrderKey);
    final order = [for (final n in names ?? const <String>[]) ...AiProvider.values.where((p) => p.name == n)];
    return [...order, ...AiProvider.values.where((p) => !order.contains(p))];
  }

  Future<void> setFallbackOrder(List<AiProvider> order) =>
      _prefs.setStringList(_fallbackOrderKey, [for (final p in order) p.name]);

  List<String> get geminiFallbackModels =>
      _prefs.getStringList(_geminiFallbackModelsKey) ?? defaultGeminiFallbackModels;
  Future<void> setGeminiFallbackModels(List<String> models) => _prefs.setStringList(_geminiFallbackModelsKey, [
    for (final m in models)
      if (m.trim().isNotEmpty) m.trim(),
  ]);

  /// Gemini models this key can use (from Settings > Test), or null if never checked.
  Set<String>? get geminiAvailableModels => _prefs.getStringList(_geminiAvailableKey)?.toSet();
  Future<void> setGeminiAvailableModels(Iterable<String> models) =>
      _prefs.setStringList(_geminiAvailableKey, models.toList()..sort());

  /// Off by default: automatic fallbacks never use a paid model (Gemini with your own key is
  /// always allowed: it is your free tier).
  bool get allowPaidFallbacks => _prefs.getBool(_allowPaidKey) ?? false;
  Future<void> setAllowPaidFallbacks(bool on) => _prefs.setBool(_allowPaidKey, on);

  /// "Auto-translate new imports to": a language code, or null (off).
  String? get autoTranslateLanguage => _prefs.getString(_autoTranslateKey);
  Future<void> setAutoTranslateLanguage(String? code) =>
      code == null ? _prefs.remove(_autoTranslateKey) : _prefs.setString(_autoTranslateKey, code);

  /// [autoTranslateLanguage] read from disk (the import worker caches prefs).
  Future<String?> loadAutoTranslateLanguage() async {
    await _prefs.reload();
    return autoTranslateLanguage;
  }

  /// "Auto-write intros for new imports" (default off).
  bool get autoWriteIntros => _prefs.getBool(_autoIntrosKey) ?? false;
  Future<void> setAutoWriteIntros(bool on) => _prefs.setBool(_autoIntrosKey, on);

  /// [autoWriteIntros] read from disk (the import worker caches prefs).
  Future<bool> loadAutoWriteIntros() async {
    await _prefs.reload();
    return autoWriteIntros;
  }

  Future<void> save(AiSettings s) async {
    await _prefs.setString(_providerKey, s.provider.name);
    await _prefs.setString(_modelKey(s.provider), s.model.trim());
    if (s.provider.baseUrl == null) await _prefs.setString(_customBaseUrlKey, normalizeBaseUrl(s.baseUrl));
  }
}

/// API keys, one per provider. Secure storage only: never shared_preferences, never logged.
abstract interface class ApiKeyStore {
  Future<String?> read(AiProvider provider);
  Future<void> write(AiProvider provider, String? key);
}

class SecureApiKeyStore implements ApiKeyStore {
  SecureApiKeyStore([FlutterSecureStorage? storage]) : _storage = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _storage;

  static String _key(AiProvider p) => 'ai_api_key_${p.name}';

  @override
  Future<String?> read(AiProvider provider) async {
    final key = (await _storage.read(key: _key(provider)))?.trim();
    return (key == null || key.isEmpty) ? null : key;
  }

  @override
  Future<void> write(AiProvider provider, String? key) async {
    final clean = key?.trim();
    if (clean == null || clean.isEmpty) {
      await _storage.delete(key: _key(provider));
    } else {
      await _storage.write(key: _key(provider), value: clean);
    }
  }
}

/// Everything an AI call needs. Built per import; holds the key only in memory.
class AiConfig {
  const AiConfig({required this.baseUrl, required this.model, required this.apiKey, this.provider = AiProvider.custom});
  final String baseUrl;
  final String model;
  final String apiKey;
  final AiProvider provider;

  /// Gemini also has a native API that takes video audio and YouTube links.
  bool get isGemini => provider == AiProvider.gemini;

  /// The same provider and key with another model (fallback models).
  AiConfig withModel(String m) => AiConfig(baseUrl: baseUrl, model: m, apiKey: apiKey, provider: provider);

  @override
  String toString() => 'AiConfig($baseUrl, $model)'; // never print the key
}

/// The usable AI config, or null when there's no key or the settings are incomplete.
Future<AiConfig?> loadAiConfig(AiSettingsStore settings, ApiKeyStore keys) async {
  final s = await settings.loadFresh(); // never a stale copy: settings apply to the next import
  if (s.problem != null) return null;
  final key = await keys.read(s.provider);
  if (key == null) return null;
  return AiConfig(baseUrl: normalizeBaseUrl(s.baseUrl), model: s.model.trim(), apiKey: key, provider: s.provider);
}

/// GET {base}/models with the key. Null when it works, else a message for people.
/// The key goes only into the Authorization header; it is never part of the message.
Future<String?> testAiProvider(Dio dio, {required String baseUrl, required String apiKey}) async {
  if (validateBaseUrl(baseUrl) case final err?) return err;
  try {
    final res = await dio.get<Object?>(
      '${normalizeBaseUrl(baseUrl)}/models',
      options: Options(
        headers: {'Authorization': 'Bearer $apiKey'},
        validateStatus: (_) => true,
        responseType: ResponseType.plain,
      ),
    );
    final code = res.statusCode ?? 0;
    if (code >= 200 && code < 300) return null;
    if (code == 400 || code == 401 || code == 403) {
      return 'The provider rejected this API key (HTTP $code). Check that you copied the whole key.';
    }
    if (code == 404) return 'Nothing found at this base URL (HTTP 404). Check the URL.';
    if (code == 429) return 'The provider is rate-limiting this key (HTTP 429). Try again in a minute.';
    return 'The provider answered with HTTP $code. Try again later.';
  } on DioException catch (e) {
    return switch (e.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.sendTimeout => 'The provider took too long to answer. Check your connection.',
      DioExceptionType.badCertificate => "The provider's HTTPS certificate isn't valid.",
      _ => "Couldn't reach the provider. Check your connection and the base URL.",
    };
  }
}
