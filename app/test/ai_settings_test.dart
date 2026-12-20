import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/settings/ai_settings.dart';

class MockDio extends Mock implements Dio {}

class MemoryKeyStore implements ApiKeyStore {
  final keys = <AiProvider, String>{};
  @override
  Future<String?> read(AiProvider provider) async => keys[provider];
  @override
  Future<void> write(AiProvider provider, String? key) async =>
      key == null || key.trim().isEmpty ? keys.remove(provider) : keys[provider] = key.trim();
}

Future<AiSettingsStore> _store([Map<String, Object> values = const {}]) async {
  SharedPreferences.setMockInitialValues(values);
  return AiSettingsStore(await SharedPreferences.getInstance());
}

void main() {
  setUpAll(() => registerFallbackValue(Options()));

  group('AiSettingsStore', () {
    test('defaults to Gemini with its default model', () async {
      final s = (await _store()).load();
      expect(s.provider, AiProvider.gemini);
      expect(s.baseUrl, 'https://generativelanguage.googleapis.com/v1beta/openai');
      expect(s.model, 'gemini-3.5-flash-lite');
      expect(s.problem, isNull);
    });

    test('OpenRouter has no default model: it is required', () async {
      final s = (await _store()).load(AiProvider.openRouter);
      expect(s.baseUrl, 'https://openrouter.ai/api/v1');
      expect(s.model, '');
      expect(s.problem, 'Enter a model name.');
    });

    test('remembers provider, model per provider and the custom base URL', () async {
      final store = await _store();
      await store.save(const AiSettings(provider: AiProvider.openRouter, baseUrl: '', model: ' some/model:free '));
      await store.save(
        const AiSettings(provider: AiProvider.custom, baseUrl: 'https://llm.example/v1/', model: 'm'),
      );
      expect(store.load().provider, AiProvider.custom);
      expect(store.load().baseUrl, 'https://llm.example/v1');
      expect(store.load(AiProvider.openRouter).model, 'some/model:free');
    });

    test('never stores a key in shared_preferences', () async {
      final store = await _store();
      await store.save(const AiSettings(provider: AiProvider.gemini, baseUrl: '', model: 'g'));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys().where((k) => k.contains('key')), isEmpty);
    });
  });

  test('base URL must be https', () {
    expect(validateBaseUrl('https://api.example.com/v1'), isNull);
    expect(validateBaseUrl('http://192.168.1.5:11434/v1'), contains('https://'));
    expect(validateBaseUrl('not a url'), isNotNull);
    expect(validateBaseUrl(''), isNotNull);
  });

  group('loadAiConfig', () {
    test('null without a key, so imports fall back to "add a key"', () async {
      expect(await loadAiConfig(await _store(), MemoryKeyStore()), isNull);
    });

    test('uses the key of the selected provider only', () async {
      final keys = MemoryKeyStore()..keys[AiProvider.openRouter] = 'or-key';
      final store = await _store({'ai_provider': 'gemini'});
      expect(await loadAiConfig(store, keys), isNull);
      keys.keys[AiProvider.gemini] = 'g-key';
      final cfg = (await loadAiConfig(store, keys))!;
      expect(cfg.apiKey, 'g-key');
      expect(cfg.model, 'gemini-3.5-flash-lite');
      expect(cfg.toString(), isNot(contains('g-key')));
    });

    test('reads settings from disk every time: a change saved by another engine applies to the next import', () async {
      final keys = MemoryKeyStore()
        ..keys[AiProvider.openRouter] = 'or-key'
        ..keys[AiProvider.gemini] = 'g-key';
      final store = await _store({'ai_provider': 'openRouter', 'ai_model_openRouter': 'some/model'});
      expect((await loadAiConfig(store, keys))!.isGemini, isFalse);

      // The app switches to Gemini; this engine's cached copy still says OpenRouter...
      SharedPreferences.setMockInitialValues({'ai_provider': 'gemini'});
      expect(store.load().provider, AiProvider.openRouter);
      // ...but the next import reads from disk.
      final cfg = (await loadAiConfig(store, keys))!;
      expect((cfg.isGemini, cfg.apiKey), (true, 'g-key'));
    });

    test('null when the model is missing', () async {
      final keys = MemoryKeyStore()..keys[AiProvider.openRouter] = 'k';
      expect(await loadAiConfig(await _store({'ai_provider': 'openRouter'}), keys), isNull);
    });
  });

  group('testAiProvider (GET {base}/models)', () {
    late MockDio dio;
    setUp(() => dio = MockDio());

    void answer(int status) => when(() => dio.get<Object?>(any(), options: any(named: 'options'))).thenAnswer(
      (_) async => Response(requestOptions: RequestOptions(), statusCode: status, data: '{}'),
    );

    test('ok on 200, with the key only in the Authorization header', () async {
      answer(200);
      expect(await testAiProvider(dio, baseUrl: 'https://llm.example/v1/', apiKey: 'sk-secret'), isNull);
      final call = verify(() => dio.get<Object?>(captureAny(), options: captureAny(named: 'options')));
      expect(call.captured[0], 'https://llm.example/v1/models');
      expect((call.captured[1] as Options).headers!['Authorization'], 'Bearer sk-secret');
    });

    for (final status in [400, 401, 403]) {
      test('rejected key ($status)', () async {
        answer(status);
        final msg = await testAiProvider(dio, baseUrl: 'https://llm.example/v1', apiKey: 'sk-secret');
        expect(msg, contains('rejected this API key'));
        expect(msg, isNot(contains('sk-secret')));
      });
    }

    test('404 points at the base URL', () async {
      answer(404);
      expect(await testAiProvider(dio, baseUrl: 'https://llm.example/v1', apiKey: 'k'), contains('base URL'));
    });

    test('network error', () async {
      when(() => dio.get<Object?>(any(), options: any(named: 'options'))).thenThrow(
        DioException(requestOptions: RequestOptions(), type: DioExceptionType.connectionError),
      );
      expect(await testAiProvider(dio, baseUrl: 'https://llm.example/v1', apiKey: 'k'), contains("Couldn't reach"));
    });

    test('refuses http:// without calling it', () async {
      expect(await testAiProvider(dio, baseUrl: 'http://llm.example/v1', apiKey: 'k'), contains('https://'));
      verifyNever(() => dio.get<Object?>(any(), options: any(named: 'options')));
    });
  });
}
