import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/import/import_inbox.dart';
import 'package:sousbro/import/import_service.dart';
import 'package:sousbro/import/llm/ai_chain.dart';
import 'package:sousbro/import/llm/client.dart';
import 'package:sousbro/import/llm/gemini.dart';
import 'package:sousbro/import/llm/model_catalog.dart';
import 'package:sousbro/import/llm/retry.dart';
import 'package:sousbro/import/llm/trace.dart';
import 'package:sousbro/import/ocr/ocr.dart';
import 'package:sousbro/import/ocr/tessdata.dart';
import 'package:sousbro/settings/ai_settings.dart';
import 'package:sousbro/ui/imports_screen.dart';

import 'helpers/fake_http.dart' hide Route;

class MemoryKeyStore implements ApiKeyStore {
  final keys = <AiProvider, String>{};
  @override
  Future<String?> read(AiProvider provider) async => keys[provider];
  @override
  Future<void> write(AiProvider provider, String? key) async =>
      key == null ? keys.remove(provider) : keys[provider] = key;
}

/// Answers from [replies] in order; an LlmError entry is thrown.
class ScriptedChat implements ChatJsonClient {
  ScriptedChat(this.replies);
  final List<Object> replies;
  int calls = 0;

  @override
  Future<String> chatJson(List<Map<String, String>> messages, {CancelToken? cancelToken}) async {
    final r = replies[calls++];
    if (r is LlmError) throw r;
    return r as String;
  }
}

const busy = LlmError('model overloaded (HTTP 503): high demand', statusCode: 503);

void main() {
  group('Retrier: backoff with jitter, Retry-After, what is retried', () {
    late List<Duration> waits;
    Retrier retrier({double random = 0.5}) => Retrier(sleep: (d) async => waits.add(d), random: _FixedRandom(random));
    setUp(() => waits = []);

    test('2 s then 5 s (jitter 0 at the midpoint), at most 3 tries, then the error', () async {
      final chat = ScriptedChat([busy, busy, busy]);
      final stages = <String>[];
      final trace = AiTrace(echo: false);
      await expectLater(
        retrier().run(() => chat.chatJson(const []), who: 'Google', trace: trace, onRetry: stages.add),
        throwsA(same(busy)),
      );
      expect(chat.calls, 3);
      expect(waits, [const Duration(seconds: 2), const Duration(seconds: 5)]);
      expect(stages, ['Google is busy, retrying (2/3)', 'Google is busy, retrying (3/3)']);
      expect(trace.toString(), contains('Google: HTTP 503, retry 2/3 in 2.0s'));
    });

    test('jitter stays within ±20%', () {
      const p = RetryPolicy();
      expect(p.waitAfter(1, random: 0), const Duration(milliseconds: 1600));
      expect(p.waitAfter(1, random: 0.999999), const Duration(milliseconds: 2400));
      expect(p.waitAfter(3, random: 0.5), const Duration(seconds: 12));
      expect(p.waitAfter(9, random: 0.5), const Duration(seconds: 12), reason: 'the last delay repeats');
    });

    test('Retry-After is respected, capped at 60 s', () async {
      final chat = ScriptedChat([
        const LlmError('slow down (HTTP 429)', statusCode: 429, retryAfter: Duration(seconds: 7)),
        const LlmError('slow down (HTTP 429)', statusCode: 429, retryAfter: Duration(minutes: 10)),
        '{"ok":1}',
      ]);
      expect(await retrier().run(() => chat.chatJson(const []), who: 'Google'), '{"ok":1}');
      expect(waits, [const Duration(seconds: 7), const Duration(seconds: 60)]);
    });

    test('parseRetryAfter: seconds or an HTTP date', () {
      expect(parseRetryAfter('12'), const Duration(seconds: 12));
      final now = DateTime.utc(2026, 12, 20, 10);
      expect(
        parseRetryAfter(HttpDate.format(now.add(const Duration(seconds: 30))), now: now),
        const Duration(seconds: 30),
      );
      expect(parseRetryAfter('soon'), isNull);
      expect(parseRetryAfter(null), isNull);
    });

    test('what is retried: 429/500/503/504, timeouts and drops; not 400/401, not a used-up daily quota', () {
      for (final s in [429, 500, 503, 504]) {
        expect(isRetryable(LlmError('x', statusCode: s)), isTrue, reason: '$s');
      }
      for (final s in [400, 401, 403, 404, 413]) {
        expect(isRetryable(LlmError('x', statusCode: s)), isFalse, reason: '$s');
      }
      expect(isRetryable(const LlmError('t', kind: LlmErrorKind.timeout)), isTrue);
      expect(isRetryable(const LlmError('d', kind: LlmErrorKind.network, dropped: true)), isTrue);
      expect(
        isRetryable(
          const LlmError('Quota exceeded for GenerateRequestsPerDayPerProjectPerModel (HTTP 429)', statusCode: 429),
        ),
        isFalse,
      );
    });

    test('a cancelled import stops waiting', () async {
      final token = CancelToken();
      final r = Retrier(sleep: (_) => Future.delayed(const Duration(hours: 1)), random: Random(1));
      final f = r.run(() => throw busy, who: 'Google', cancelToken: token);
      token.cancel();
      await expectLater(f, throwsA(isA<DioException>()));
    });
  });

  group('FallbackChatClient', () {
    test('tries candidates in order, skips with a reason, keeps the one that answered', () async {
      final trace = AiTrace(echo: false);
      final second = ScriptedChat(['{"a":1}', '{"a":2}']);
      final c = FallbackChatClient(
        [
          AiCandidate(label: 'Gemini a', who: 'Google', open: () async => (ScriptedChat([busy]), null)),
          const AiCandidate(label: 'OpenRouter x', who: 'OpenRouter', skip: 'paid model'),
          AiCandidate(label: 'Gemini b', who: 'Google', open: () async => (second, null)),
        ],
        retrier: Retrier(policy: RetryPolicy.once),
        trace: trace,
      );
      expect(await c.chatJson(const []), '{"a":1}');
      expect(await c.chatJson(const []), '{"a":2}', reason: 'the validation retry stays with the model that answered');
      expect(c.answeredBy, 'Gemini b');
      final t = trace.toString();
      expect(t, contains('attempt Gemini a: failed (HTTP 503)'));
      expect(t, contains('attempt OpenRouter x: skipped: paid model'));
      expect(t, contains('attempt Gemini b: answered'));
    });

    test('all fail: the last error, and every attempt in the trace', () async {
      final trace = AiTrace(echo: false);
      final c = FallbackChatClient(
        [
          AiCandidate(label: 'A', who: 'Google', open: () async => (ScriptedChat([busy]), null)),
          AiCandidate(
            label: 'B',
            who: 'Google',
            open: () async => throw const LlmError('upload', kind: LlmErrorKind.upload),
          ),
        ],
        retrier: Retrier(policy: RetryPolicy.once),
        trace: trace,
      );
      await expectLater(
        c.chatJson(const []),
        throwsA(isA<LlmError>().having((e) => e.kind, 'kind', LlmErrorKind.upload)),
      );
      expect(trace.toString(), contains('attempt B: failed to start (upload)'));
    });
  });

  group('provider chain', () {
    test('both keys: the selected provider first, then the fallback order; settings re-read from disk', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AiSettingsStore(await SharedPreferences.getInstance());
      await store.save(const AiSettings(provider: AiProvider.gemini, baseUrl: '', model: 'gemini-3.8-flash'));
      await store.save(const AiSettings(provider: AiProvider.openRouter, baseUrl: '', model: 'some/model'));
      final keys = MemoryKeyStore()
        ..keys[AiProvider.gemini] = 'g-key'
        ..keys[AiProvider.openRouter] = 'or-key';
      final chain = (await loadAiChain(store, keys))!;
      expect([for (final c in chain.providers) c.provider], [AiProvider.openRouter, AiProvider.gemini]);
      expect(chain.selected, AiProvider.openRouter);
      expect(chain.gemini!.apiKey, 'g-key');
      expect(chain.geminiModels, ['gemini-3.8-flash', 'gemini-flash-latest', 'gemini-flash-lite-latest']);
      expect(chain.allowPaid, isFalse, reason: 'paid fallbacks are off by default');
      expect(chain.describe(), isNot(contains('key')));
    });

    test('no keys: no chain', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AiSettingsStore(await SharedPreferences.getInstance());
      expect(await loadAiChain(store, MemoryKeyStore()), isNull);
    });

    group('text steps never use a paid model automatically', () {
      const gemini = AiConfig(
        baseUrl: 'https://g.example',
        model: 'gemini-x',
        apiKey: 'g',
        provider: AiProvider.gemini,
      );
      AiConfig or(String model) =>
          AiConfig(baseUrl: 'https://openrouter.ai/api/v1', model: model, apiKey: 'o', provider: AiProvider.openRouter);
      const custom = AiConfig(baseUrl: 'https://c.example', model: 'c', apiKey: 'c', provider: AiProvider.custom);

      Future<List<String?>> skips(AiChain chain, {List<Map<String, Object?>> catalog = const []}) async {
        final steps = AiSteps(
          chain,
          trace: AiTrace(echo: false),
          textClient: (c, _) => ScriptedChat(const []),
          catalogDio: fakeDio(
            FakeAdapter({
              openRouterModelsUrl: (_) => ResponseBody.fromString(jsonEncode({'data': catalog}), 200),
            }),
          ),
        );
        return [
          for (final c in steps.text())
            if (c.open != null) (await c.open!()).$2 else c.skip,
        ];
      }

      test('OpenRouter as a fallback: ":free" yes, zero price yes, paid no', () async {
        expect(await skips(AiChain(providers: [gemini, or('x/y:free')], selected: AiProvider.gemini)), [null, null]);
        final catalog = [
          {
            'id': 'x/zero',
            'pricing': {'prompt': '0', 'completion': '0'},
          },
          {
            'id': 'x/paid',
            'pricing': {'prompt': '0.000002', 'completion': '0.000004'},
          },
        ];
        expect(
          await skips(
            AiChain(providers: [gemini, or('x/zero')], selected: AiProvider.gemini),
            catalog: catalog,
          ),
          [null, null],
        );
        expect(
          await skips(
            AiChain(providers: [gemini, or('x/paid')], selected: AiProvider.gemini),
            catalog: catalog,
          ),
          [null, 'paid model'],
        );
        expect(
          await skips(
            AiChain(providers: [gemini, or('x/paid')], selected: AiProvider.gemini, allowPaid: true),
            catalog: catalog,
          ),
          [null, null],
        );
      });

      test('the selected provider is always used as set; a custom fallback is skipped (pricing unknown)', () async {
        expect(await skips(AiChain(providers: [or('x/paid'), gemini], selected: AiProvider.openRouter)), [null, null]);
        expect(await skips(AiChain(providers: [gemini, custom], selected: AiProvider.gemini)), [
          null,
          'pricing unknown (custom provider)',
        ]);
      });
    });
  });

  group('model catalogs', () {
    test('OpenRouter: video input and free detection', () {
      final m = OpenRouterModel.fromJson({
        'id': 'google/gemini-flash:free',
        'architecture': {
          'input_modalities': ['text', 'video'],
        },
        'pricing': {'prompt': '0', 'completion': '0'},
      });
      expect((m.takesVideo, m.isFree, m.isGoogle), (true, true, true));
      final paid = OpenRouterModel.fromJson({
        'id': 'other/x',
        'pricing': {'prompt': '0.1', 'completion': '0'},
      });
      expect((paid.takesVideo, paid.isFree, paid.isGoogle), (false, false, false));
    });

    test('Gemini: only generateContent models, without "models/", key in a header not the URL', () async {
      final adapter = FakeAdapter({
        '$geminiNativeBase/models?pageSize=1000': (_) => ResponseBody.fromString(
          jsonEncode({
            'models': [
              {
                'name': 'models/gemini-flash-latest',
                'supportedGenerationMethods': ['generateContent'],
              },
              {
                'name': 'models/text-embedding',
                'supportedGenerationMethods': ['embedContent'],
              },
            ],
          }),
          200,
        ),
      });
      expect(await fetchGeminiModels(fakeDio(adapter), 'secret'), {'gemini-flash-latest'});
      expect(adapter.requests.single.uri.toString(), isNot(contains('secret')));
      expect(adapter.requests.single.headers['x-goog-api-key'], 'secret');
    });
  });

  group('OCR language data', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('sousbro-tess-test-'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('pinned: fast eng+hin+mar is 7.4 MB, best is 40.7 MB, from github.com', () {
      expect(TessdataSet.fast.totalBytes, 4113088 + 1122751 + 2118233);
      expect(TessdataSet.fast.sizeLabel, '7.4 MB');
      expect(TessdataSet.best.sizeLabel, '40.7 MB');
      expect(TessdataSet.fast.languages, 'eng+hin+mar');
      for (final set in TessdataSet.values) {
        for (final f in set.files) {
          expect(Uri.parse(set.url(f)).host, 'github.com');
          expect(f.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
        }
      }
    });

    FakeAdapter serving(TessdataSet set) => FakeAdapter({
      for (final f in set.files) set.url(f): (_) => ResponseBody(Stream.value(Uint8List(f.bytes)), 200),
    });

    test('a file that fails its checksum is deleted and the download fails', () async {
      final store = TessdataStore(tmp, dio: fakeDio(serving(TessdataSet.fast)), sha256: (_) async => 'not-it');
      await expectLater(store.download(TessdataSet.fast), throwsA(isA<TessdataError>()));
      expect(store.installed(TessdataSet.fast), isFalse);
      expect(tmp.listSync(recursive: true).whereType<File>(), isEmpty);
    });

    test('matching checksums: installed', () async {
      final bySize = {for (final f in TessdataSet.fast.files) f.bytes: f.sha256};
      final store = TessdataStore(
        tmp,
        dio: fakeDio(serving(TessdataSet.fast)),
        sha256: (p) async => bySize[File(p).lengthSync()]!,
      );
      final progress = <int>[];
      await store.download(TessdataSet.fast, onProgress: (done, _) => progress.add(done));
      expect(store.installed(TessdataSet.fast), isTrue);
      expect(store.active, TessdataSet.fast);
      expect(progress.last, TessdataSet.fast.totalBytes);
    });

    test('offline: a clear error, nothing left behind', () async {
      final store = TessdataStore(tmp, dio: fakeDio(FakeAdapter()), sha256: (_) async => '');
      await expectLater(
        store.download(TessdataSet.fast),
        throwsA(isA<TessdataError>().having((e) => e.message, 'message', contains('Check your connection'))),
      );
      expect(tmp.listSync(recursive: true).whereType<File>(), isEmpty);
    });

    test('mergeOcrLines: unique lines in order, blanks dropped', () {
      expect(mergeOcrLines(['2 cups rice\n\n1 tbsp ghee', '1 tbsp ghee\nSalt']), '2 cups rice\n1 tbsp ghee\nSalt');
    });
  });

  group('Imports screen', () {
    InboxEntry entry(ImportStatus status, {String? stage, String? saved, bool draft = false}) => InboxEntry(
      id: 'i',
      source: ImportSource.share,
      url: 'https://www.instagram.com/reel/x/',
      createdAt: DateTime.utc(2026, 12, 20),
      status: status,
      stage: stage,
      savedRecipeId: saved,
      title: status == ImportStatus.done ? 'Dal' : null,
      failure: status == ImportStatus.failed ? ImportFailure.failed : null,
      message: status == ImportStatus.failed ? 'Google is busy.' : null,
    );

    Future<List<String>> pump(WidgetTester tester, InboxEntry e) async {
      final taps = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ImportTile(
              entry: e,
              onCancel: (_) => taps.add('cancel'),
              onRetry: (_) => taps.add('retry'),
              onDismiss: (_) => taps.add('dismiss'),
              onOpen: (_) => taps.add('open'),
            ),
          ),
        ),
      );
      return taps;
    }

    testWidgets('queued: Waiting, Cancel', (tester) async {
      final taps = await pump(tester, entry(ImportStatus.queued, stage: 'Waiting…'));
      expect(find.textContaining('Waiting'), findsWidgets);
      await tester.tap(find.text('Cancel'));
      expect(taps, ['cancel']);
    });

    testWidgets('retrying: shows the attempt', (tester) async {
      await pump(tester, entry(ImportStatus.running, stage: 'Google is busy, retrying (2/3)…'));
      expect(find.textContaining('Retrying'), findsOneWidget);
      expect(find.textContaining('retrying (2/3)'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
    });

    testWidgets('failed: Retry and View details', (tester) async {
      final taps = await pump(tester, entry(ImportStatus.failed));
      expect(find.textContaining('Google is busy.'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('View details'));
      expect(taps, ['retry', 'open']);
    });

    testWidgets('saved: Open recipe', (tester) async {
      final taps = await pump(tester, entry(ImportStatus.done, saved: 'r1'));
      await tester.tap(find.text('Open recipe'));
      expect(taps, ['open']);
    });

    test('badge counts what needs a look', () {
      final draft = InboxEntry(
        id: 'd',
        source: ImportSource.paste,
        url: 'u',
        createdAt: DateTime.utc(2026),
        recipe: null,
      );
      expect(
        importsBadgeCount([
          entry(ImportStatus.queued),
          entry(ImportStatus.running),
          entry(ImportStatus.failed),
          entry(ImportStatus.done, saved: 'r'),
          draft,
        ]),
        3,
      );
    });
  });
}

class _FixedRandom implements Random {
  _FixedRandom(this.value);
  final double value;
  @override
  double nextDouble() => value;
  @override
  int nextInt(int max) => 0;
  @override
  bool nextBool() => false;
}
