import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:sousbro/import/import_client.dart';

class MockDio extends Mock implements Dio {}

Response<Map<String, dynamic>> _res(String path, Map<String, dynamic> data, [int status = 200]) => Response(
  requestOptions: RequestOptions(path: path),
  data: data,
  statusCode: status,
);

DioException _httpError(String path, int status, [String? detail]) => DioException(
  requestOptions: RequestOptions(path: path),
  type: DioExceptionType.badResponse,
  response: Response(
    requestOptions: RequestOptions(path: path),
    statusCode: status,
    data: {'detail': ?detail},
  ),
);

DioException _networkError(String path) => DioException(
  requestOptions: RequestOptions(path: path),
  type: DioExceptionType.connectionError,
);

Map<String, dynamic> _job(
  String status, {
  String? progress,
  Map<String, dynamic>? result,
  Map<String, dynamic>? error,
}) => {'job_id': 'j1', 'status': status, 'progress': progress, 'result': result, 'error': error};

const _recipeJson = {
  'id': '6f1c1b2e-5b4a-4c1e-9d55-0a4c2f9d1e01',
  'title': 'Dal tadka',
  'ingredient_groups': [
    {
      'name': null,
      'items': [
        {'raw': '1 katori toor dal', 'quantity': 1, 'unit': 'katori', 'item': 'toor dal'},
      ],
    },
  ],
  'steps': [
    {'text': 'Pressure cook the dal.', 'timer_sec': 600},
  ],
  'tags': ['dal'],
  'diet': [],
  'source_url': 'https://www.instagram.com/reel/abc/',
  'source_author': '@chef',
  'source_platform': 'instagram',
  'created_at': '2026-12-20T10:00:00Z',
  'updated_at': '2026-12-20T10:00:00Z',
};

void main() {
  late MockDio dio;
  late Queue<Object> jobReplies; // each GET /jobs/j1 pops one: a Map (job) or an exception

  setUpAll(() => registerFallbackValue(CancelToken()));

  setUp(() {
    dio = MockDio();
    jobReplies = Queue();
    when(() => dio.get<Map<String, dynamic>>('/jobs/j1', cancelToken: any(named: 'cancelToken'))).thenAnswer((_) async {
      final next = jobReplies.removeFirst();
      if (next is Exception) throw next;
      return _res('/jobs/j1', next as Map<String, dynamic>);
    });
  });

  void acceptImport() => when(
    () => dio.post<Map<String, dynamic>>(
      '/import',
      data: any(named: 'data'),
      cancelToken: any(named: 'cancelToken'),
    ),
  ).thenAnswer((_) async => _res('/import', {'job_id': 'j1'}, 202));

  ImportClient client() => ImportClient(dio, pollInterval: Duration.zero);

  test('polls until done and returns the recipe with its extraction method', () async {
    acceptImport();
    jobReplies.addAll([
      _job('queued'),
      _job('running', progress: 'fetching'),
      _job('done', result: {'status': 'ok', 'recipe': _recipeJson, 'extraction_method': 'llm'}),
    ]);

    final states = await client().start('https://example.com/dal').states.toList();

    expect(states, hasLength(3));
    expect(states[0], isA<ImportInProgress>().having((s) => s.queued, 'queued', isTrue));
    expect(states[1], isA<ImportInProgress>().having((s) => s.progress, 'progress', 'fetching'));
    final recipe = (states[2] as ImportSucceeded).recipe;
    expect(recipe.title, 'Dal tadka');
    expect(recipe.extractionMethod, 'llm');
    expect(recipe.needsCheck, isTrue);
    expect(recipe.ingredientGroups.single.items.single.unit, 'katori');
    expect(recipe.sourceAuthor, '@chef');
    verify(
      () => dio.post<Map<String, dynamic>>(
        '/import',
        data: {'url': 'https://example.com/dal'},
        cancelToken: any(named: 'cancelToken'),
      ),
    ).called(1);
    verify(() => dio.get<Map<String, dynamic>>('/jobs/j1', cancelToken: any(named: 'cancelToken'))).called(3);
  });

  test('a failed job maps its error code to a friendly failure', () async {
    acceptImport();
    jobReplies.add(_job('failed', error: {'code': 502, 'detail': 'timed out'}));

    final last = await client().start('https://example.com/x').states.last;

    expect(last, isA<ImportFailed>());
    final failed = last as ImportFailed;
    expect(failed.kind, ImportFailure.siteUnreachable);
    expect(failed.detail, 'timed out');
  });

  test('needs_llm_fallback and blocked results end the import with their own failures', () async {
    acceptImport();
    jobReplies.add(
      _job('done', result: {'status': 'needs_llm_fallback', 'source_url': 'https://e.com', 'reason': 'no schema'}),
    );
    final fallback = await client().start('https://e.com').states.last as ImportFailed;
    expect(fallback.kind, ImportFailure.needsLlmFallback);
    expect(fallback.detail, 'no schema');

    jobReplies.add(
      _job(
        'done',
        result: {'status': 'blocked', 'source_url': 'https://e.com', 'http_status': 403, 'reason': 'cloudflare'},
      ),
    );
    final blocked = await client().start('https://e.com').states.last as ImportFailed;
    expect(blocked.kind, ImportFailure.blocked);
    expect(blocked.message, 'cloudflare'); // the server's reason is the message
    expect(blocked.detail, 'HTTP 403');
  });

  test('a restricted video shows the server reason, not a network error', () async {
    acceptImport();
    const reason =
        'This Instagram video is restricted to certain audiences. Export cookies.txt from a '
        'logged-in browser and set SOUSBRO_YTDLP_COOKIES to its path, or paste the caption text instead';
    jobReplies.add(
      _job(
        'done',
        result: {
          'status': 'blocked',
          'source_url': 'https://www.instagram.com/reel/x/',
          'http_status': null,
          'reason': reason,
        },
      ),
    );

    final failed = await client().start('https://www.instagram.com/reel/x/').states.last as ImportFailed;

    expect(failed.kind, ImportFailure.blocked);
    expect(failed.message, reason);
    expect(failed.detail, isNull);
  });

  test('an unknown server error (500) is a generic failure that keeps its detail', () async {
    acceptImport();
    jobReplies.add(_job('failed', error: {'code': 500, 'detail': 'video fetch failed: Unsupported URL'}));

    final failed = await client().start('https://e.com').states.last as ImportFailed;

    expect(failed.kind, ImportFailure.failed);
    expect(failed.message, isNot(contains("Couldn't reach")));
    expect(failed.detail, 'video fetch failed: Unsupported URL');
  });

  test('POST errors fail without polling', () async {
    when(
      () => dio.post<Map<String, dynamic>>(
        '/import',
        data: any(named: 'data'),
        cancelToken: any(named: 'cancelToken'),
      ),
    ).thenThrow(_httpError('/import', 503, 'job queue unavailable'));
    final queueDown = await client().start('https://e.com').states.last as ImportFailed;
    expect(queueDown.kind, ImportFailure.queueDown);

    when(
      () => dio.post<Map<String, dynamic>>(
        '/import',
        data: any(named: 'data'),
        cancelToken: any(named: 'cancelToken'),
      ),
    ).thenThrow(_networkError('/import'));
    final unreachable = await client().start('https://e.com').states.last as ImportFailed;
    expect(unreachable.kind, ImportFailure.serverUnreachable);

    verifyNever(() => dio.get<Map<String, dynamic>>(any(), cancelToken: any(named: 'cancelToken')));
  });

  test('a brief network blip while polling is retried', () async {
    acceptImport();
    jobReplies.addAll([
      _job('running'),
      _networkError('/jobs/j1'),
      _job('done', result: {'status': 'ok', 'recipe': _recipeJson, 'extraction_method': 'schema'}),
    ]);

    final last = await client().start('https://e.com').states.last;

    expect(last, isA<ImportSucceeded>());
    expect((last as ImportSucceeded).recipe.needsCheck, isFalse);
  });

  test('repeated network errors while polling give up as server unreachable', () async {
    acceptImport();
    jobReplies.addAll([_networkError('/jobs/j1'), _networkError('/jobs/j1'), _networkError('/jobs/j1')]);

    final last = await client().start('https://e.com').states.last as ImportFailed;

    expect(last.kind, ImportFailure.serverUnreachable);
  });

  test('an expired job (404) is reported as lost', () async {
    acceptImport();
    jobReplies.add(_httpError('/jobs/j1', 404, 'no such job'));

    final last = await client().start('https://e.com').states.last as ImportFailed;

    expect(last.kind, ImportFailure.jobExpired);
  });

  test('cancel stops polling and ends with ImportCancelled', () async {
    acceptImport();
    jobReplies.addAll(List.generate(50, (_) => _job('running')));
    final run = ImportClient(dio, pollInterval: const Duration(milliseconds: 20)).start('https://e.com');

    final seen = <ImportState>[];
    final done = run.states.forEach((s) {
      seen.add(s);
      if (s is ImportInProgress) run.cancel();
    });
    await done;
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(seen.last, isA<ImportCancelled>());
    expect(run.isCancelled, isTrue);
    verify(() => dio.get<Map<String, dynamic>>('/jobs/j1', cancelToken: any(named: 'cancelToken'))).called(1);
  });

  group('checkHealth', () {
    test('returns null when healthy', () async {
      when(() => dio.get<Object?>('/health')).thenAnswer(
        (_) async => Response(
          requestOptions: RequestOptions(path: '/health'),
          data: {'status': 'ok'},
          statusCode: 200,
        ),
      );
      expect(await client().checkHealth(), isNull);
    });

    test('explains an unreachable server and a down queue', () async {
      when(() => dio.get<Object?>('/health')).thenThrow(_networkError('/health'));
      expect(await client().checkHealth(), serverUnreachableMessage);

      when(() => dio.get<Object?>('/health')).thenThrow(_httpError('/health', 503));
      expect(await client().checkHealth(), contains('Redis'));
    });
  });
}
