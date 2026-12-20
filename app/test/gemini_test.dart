import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/import/llm/client.dart';
import 'package:sousbro/import/llm/gemini.dart';
import 'package:sousbro/import/llm/retry.dart';
import 'package:sousbro/import/llm/trace.dart';
import 'package:sousbro/settings/ai_settings.dart';

import 'helpers/fake_http.dart';

const ai = AiConfig(
  baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
  model: 'models/gemini-x',
  apiKey: 'secret-key',
  provider: AiProvider.gemini,
);
const generateUrl = '$geminiNativeBase/models/gemini-x:generateContent';

Route geminiReply(Object body, {int status = 200}) =>
    (_) => ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        'content-type': ['application/json'],
      },
    );

Map<String, Object?> textReply(String text) => {
  'candidates': [
    {
      'content': {
        'parts': [
          {'text': 'thinking...', 'thought': true},
          {'text': text},
        ],
      },
    },
  ],
};

final messages = [
  {'role': 'system', 'content': 'SYS'},
  {'role': 'user', 'content': 'caption'},
  {'role': 'assistant', 'content': 'bad'},
  {'role': 'user', 'content': 'fix it'},
];

/// A Dio whose every call throws [error] as-is (not wrapped in a DioException).
class ThrowingDio implements Dio {
  ThrowingDio(this.error);
  final Object error;
  int calls = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls++;
    return Future<Never>.error(error);
  }
}

/// Android cutting a backgrounded app's network.
DioException aborted(RequestOptions req) => DioException(
  requestOptions: req,
  type: DioExceptionType.unknown,
  error: const SocketException(
    'Software caused connection abort',
    osError: OSError('Software caused connection abort', 103),
  ),
);

void main() {
  test('request: system instruction, media first on the first user turn, model role, JSON mode', () {
    final c = GeminiNativeClient(ai, media: const [YoutubeMedia('https://www.youtube.com/watch?v=abcDEF12345')]);
    final body = c.buildRequest(messages);
    expect(body['systemInstruction'], {
      'parts': [
        {'text': 'SYS'},
      ],
    });
    final contents = body['contents'] as List;
    expect(contents.map((c) => (c as Map)['role']), ['user', 'model', 'user']);
    final first = (contents.first as Map)['parts'] as List;
    expect(first.first, {
      'fileData': {'fileUri': 'https://www.youtube.com/watch?v=abcDEF12345'},
      'videoMetadata': {'fps': 0.2},
    });
    expect(first.last, {'text': 'caption'});
    expect(((contents.last as Map)['parts'] as List), hasLength(1)); // media only once
    expect(body['generationConfig'], {'temperature': 0, 'responseMimeType': 'application/json'});
  });

  test('inline audio is base64 with its MIME type; video parts carry their fps, audio none', () {
    final audio = InlineMedia(Uint8List.fromList([1, 2, 3]), 'audio/m4a', fps: 1).toPart();
    expect(audio, {
      'inlineData': {'mimeType': 'audio/m4a', 'data': 'AQID'},
    });
    expect(const FileMedia('u', 'video/mp4', fps: clipFps).toPart()['videoMetadata'], {'fps': 1.0});
    expect(const FileMedia('u', 'video/mp4').toPart().containsKey('videoMetadata'), isFalse);
  });

  test('silent video + its audio: two parts before the text, MEDIUM resolution', () {
    final c = GeminiNativeClient(
      ai,
      media: [
        InlineMedia(Uint8List.fromList([1]), 'video/mp4', fps: clipFps),
        InlineMedia(Uint8List.fromList([2]), 'audio/m4a', fps: clipFps),
      ],
      requestedResolution: MediaResolution.medium,
    );
    final body = c.buildRequest(messages);
    final parts = ((body['contents'] as List).first as Map)['parts'] as List;
    expect(parts.map((p) => (p as Map).keys.toSet()), [
      {'inlineData', 'videoMetadata'},
      {'inlineData'},
      {'text'},
    ]);
    expect((body['generationConfig'] as Map)['mediaResolution'], 'MEDIA_RESOLUTION_MEDIUM');
  });

  test('MEDIUM rejected by the model: retried once with LOW', () async {
    final bodies = <Map<String, Object?>>[];
    final adapter = FakeAdapter({
      generateUrl: (req) {
        final body = jsonDecode(req.data as String) as Map<String, Object?>;
        bodies.add(body);
        final res = (body['generationConfig'] as Map)['mediaResolution'];
        return res == 'MEDIA_RESOLUTION_MEDIUM'
            ? geminiReply({
                'error': {'message': 'Invalid value at generation_config.media_resolution'},
              }, status: 400)(req)
            : geminiReply(textReply('{"title": "x"}'))(req);
      },
    });
    final c = GeminiNativeClient(ai, dio: fakeDio(adapter), requestedResolution: MediaResolution.medium);
    expect(await c.chatJson(messages), '{"title": "x"}');
    expect(bodies.map((b) => (b['generationConfig'] as Map)['mediaResolution']), [
      'MEDIA_RESOLUTION_MEDIUM',
      'MEDIA_RESOLUTION_LOW',
    ]);
    expect(c.resolution, MediaResolution.low);
    expect(c.trace.toString(), contains('rejected MEDIA_RESOLUTION_MEDIUM'));
  });

  test('other 400s are not retried', () async {
    final adapter = FakeAdapter({
      generateUrl: geminiReply({
        'error': {'message': 'Request payload size exceeds the limit'},
      }, status: 400),
    });
    final c = GeminiNativeClient(ai, dio: fakeDio(adapter), requestedResolution: MediaResolution.medium);
    await expectLater(c.chatJson(messages), throwsA(isA<LlmError>().having((e) => e.statusCode, 'status', 400)));
    expect(adapter.requests, hasLength(1));
  });

  group('network failures are told apart, with their cause', () {
    Future<LlmError> err(Route r) async {
      final c = GeminiNativeClient(ai, dio: fakeDio(FakeAdapter({generateUrl: r})));
      try {
        await c.chatJson(messages);
      } on LlmError catch (e) {
        return e;
      }
      fail('no error');
    }

    test('connection closed before the answer: network, cause kept, URL query dropped', () async {
      final e = await err(
        (req) => throw DioException.connectionError(
          requestOptions: req,
          reason: 'Connection closed before full header was received',
          error: HttpException(
            'Connection closed before full header was received',
            uri: Uri.parse('$generateUrl?key=secret-key&sig=TOKEN'),
          ),
        ),
      );
      expect(e.kind, LlmErrorKind.network);
      expect(e.statusCode, isNull);
      expect(e.message, contains('Connection closed before full header was received'));
      expect(e.message, isNot(contains('secret-key')));
      expect(e.message, isNot(contains('TOKEN')));
    });

    test('no answer in time: timeout', () async {
      final e = await err(fails(DioExceptionType.receiveTimeout));
      expect(e.kind, LlmErrorKind.timeout);
      expect(e.message, contains('waiting for the answer'));
    });

    test('HTTP error: http kind with status and provider message', () async {
      final e = await err(
        geminiReply({
          'error': {'message': 'The model is overloaded'},
        }, status: 503),
      );
      expect((e.kind, e.statusCode, e.message), (LlmErrorKind.http, 503, 'LLM HTTP 503: The model is overloaded'));
    });
  });

  group('trace', () {
    test('redactUrl keeps scheme, host and path only', () {
      expect(redactUrl('https://cdn.example/v/clip.mp4?oe=1&_nc_sig=abc#t=3'), 'https://cdn.example/v/clip.mp4');
      expect(redactUrl('https://user:pw@h.example:8443/p?q'), 'https://h.example:8443/p');
      expect(
        scrubUrls('failed, uri = https://h.example/u?upload_id=T1 and http://x.example/?a=b'),
        'failed, uri = https://h.example/u and http://x.example/',
      );
    });

    test('never holds the key, auth headers, signed query strings or media bytes', () async {
      final tmp = Directory.systemTemp.createTempSync('sousbro-trace-test-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final marker = utf8.encode('MEDIA-BYTES-MARKER-0123456789');
      final big = File('${tmp.path}/clip.mp4')..writeAsBytesSync(marker);
      const uploadUrl = '$geminiUploadBase/files?upload_id=UPLOADTOKEN&upload_protocol=resumable';
      final adapter = FakeAdapter({
        '$geminiUploadBase/files': (_) => ResponseBody.fromString(
          '{}',
          200,
          headers: {
            'x-goog-upload-url': [uploadUrl],
          },
        ),
        uploadUrl: geminiReply({
          'file': {'name': 'files/abc', 'uri': '$geminiNativeBase/files/abc?sig=FILETOKEN', 'state': 'ACTIVE'},
        }),
        '$geminiNativeBase/files/abc': (_) => ResponseBody.fromString('{}', 200),
        generateUrl: geminiReply({
          'error': {'message': 'Bad media https://cdn.example/x.mp4?oh=CDNTOKEN secret-key'},
        }, status: 400),
      });
      final trace = AiTrace(secrets: [ai.apiKey], echo: false);
      final files = GeminiFiles(ai.apiKey, dio: fakeDio(adapter), pollInterval: Duration.zero, trace: trace);
      final f = await files.upload(big.path, 'video/mp4');
      final c = GeminiNativeClient(
        ai,
        dio: fakeDio(adapter),
        trace: trace,
        media: [
          FileMedia(f.uri, 'video/mp4', fps: clipFps, sizeBytes: marker.length),
          InlineMedia(Uint8List.fromList(marker), 'audio/m4a'),
          const YoutubeMedia('https://www.youtube.com/watch?v=abcDEF12345'),
        ],
      );
      await expectLater(c.chatJson(messages), throwsA(isA<LlmError>()));
      await files.delete(f.name);

      final text = trace.toString();
      expect(text, contains('generate -> HTTP 400'));
      expect(text, contains('upload bytes POST $geminiUploadBase/files '));
      for (final banned in [
        'secret-key',
        'x-goog-api-key',
        'Authorization',
        'UPLOADTOKEN',
        'FILETOKEN',
        'CDNTOKEN',
        'abcDEF12345',
        '?',
        'MEDIA-BYTES-MARKER',
        base64Encode(marker),
        base64Encode(marker).substring(0, 16),
      ]) {
        expect(text, isNot(contains(banned)), reason: banned);
      }
    });
  });

  test('posts to the native endpoint with the key in x-goog-api-key only; skips thought parts', () async {
    final adapter = FakeAdapter({generateUrl: geminiReply(textReply('```json\n{"title": "x"}\n```'))});
    final c = GeminiNativeClient(ai, dio: fakeDio(adapter));
    expect(await c.chatJson(messages), '{"title": "x"}');
    final req = adapter.requests.single;
    expect(req.headers['x-goog-api-key'], 'secret-key');
    expect(req.headers.containsKey('Authorization'), isFalse);
    expect(req.uri.toString(), isNot(contains('secret-key')));
  });

  test('errors: bad key, quota, blocked prompt; never echo the key', () async {
    Future<LlmError> err(Route r) async {
      final c = GeminiNativeClient(ai, dio: fakeDio(FakeAdapter({generateUrl: r})));
      try {
        await c.chatJson(messages);
      } on LlmError catch (e) {
        return e;
      }
      fail('no error');
    }

    final bad = await err(
      geminiReply({
        'error': {'message': 'API key not valid'},
      }, status: 400),
    );
    expect((bad.statusCode, bad.message), (400, 'LLM HTTP 400: API key not valid'));
    expect((await err(geminiReply({}, status: 429))).statusCode, 429);
    final blocked = await err(
      geminiReply({
        'promptFeedback': {'blockReason': 'SAFETY'},
      }),
    );
    expect(blocked.message, 'Gemini refused the request (SAFETY)');
    expect(bad.message, isNot(contains('secret-key')));
  });

  test('mimeForMediaPath', () {
    expect(mimeForMediaPath('/c/audio.m4a'), 'audio/m4a');
    expect(mimeForMediaPath('/c/audio.webm'), 'audio/webm');
    expect(mimeForMediaPath('/c/audio.opus'), 'audio/opus');
    expect(mimeForMediaPath('/c/audio.mp4'), 'video/mp4');
    expect(mimeForMediaPath('/c/audio.xyz'), isNull);
  });

  group('Files API', () {
    late Directory tmp;
    late String path;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('sousbro-files-test-');
      path = '${tmp.path}/audio.webm';
      File(path).writeAsBytesSync(List.filled(100, 7));
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    const uploadUrl = 'https://generativelanguage.googleapis.com/upload/v1beta/files?upload_id=xyz';

    test('resumable upload, waits for ACTIVE, deletes', () async {
      final adapter = FakeAdapter({
        '$geminiUploadBase/files': (_) => ResponseBody.fromString(
          '{}',
          200,
          headers: {
            'x-goog-upload-url': [uploadUrl],
          },
        ),
        uploadUrl: geminiReply({
          'file': {'name': 'files/abc', 'uri': 'https://g/files/abc', 'state': 'PROCESSING'},
        }),
        '$geminiNativeBase/files/abc': (req) => req.method == 'DELETE'
            ? ResponseBody.fromString('{}', 200)
            : ResponseBody.fromString(
                jsonEncode({'name': 'files/abc', 'uri': 'https://g/files/abc', 'state': 'ACTIVE'}),
                200,
              ),
      });
      final files = GeminiFiles('secret-key', dio: fakeDio(adapter), pollInterval: Duration.zero);
      final f = await files.upload(path, 'audio/webm');
      expect(f, (name: 'files/abc', uri: 'https://g/files/abc'));
      final start = adapter.requests.first;
      expect(start.headers['X-Goog-Upload-Command'], 'start');
      expect(start.headers['X-Goog-Upload-Header-Content-Length'], '100');
      expect(start.headers['X-Goog-Upload-Header-Content-Type'], 'audio/webm');
      expect(adapter.requests[1].headers['X-Goog-Upload-Command'], 'upload, finalize');
      expect(adapter.requests[2].method, 'GET');

      await files.delete(f.name);
      expect(adapter.requests.last.method, 'DELETE');
    });

    test('processing fails: the upload is deleted and the error reported', () async {
      final adapter = FakeAdapter({
        '$geminiUploadBase/files': (_) => ResponseBody.fromString(
          '{}',
          200,
          headers: {
            'x-goog-upload-url': [uploadUrl],
          },
        ),
        uploadUrl: geminiReply({
          'file': {'name': 'files/abc', 'uri': 'u', 'state': 'FAILED'},
        }),
        '$geminiNativeBase/files/abc': (_) => ResponseBody.fromString('{}', 200),
      });
      final files = GeminiFiles('k', dio: fakeDio(adapter));
      await expectLater(
        files.upload(path, 'audio/webm'),
        throwsA(isA<LlmError>().having((e) => e.kind, 'kind', LlmErrorKind.upload)),
      );
      expect(adapter.requests.last.method, 'DELETE');
    });

    test('connection reset while sending the file: an upload failure, not "unreachable"', () async {
      final adapter = FakeAdapter({
        '$geminiUploadBase/files': (_) => ResponseBody.fromString(
          '{}',
          200,
          headers: {
            'x-goog-upload-url': [uploadUrl],
          },
        ),
        uploadUrl: (req) => throw DioException(
          requestOptions: req,
          type: DioExceptionType.unknown,
          error: const SocketException('Connection reset by peer'),
        ),
      });
      final files = GeminiFiles('k', dio: fakeDio(adapter), trace: AiTrace(echo: false));
      try {
        await files.upload(path, 'audio/webm');
        fail('no error');
      } on LlmError catch (e) {
        expect(e.kind, LlmErrorKind.upload);
        expect(e.message, contains('sending the file'));
        expect(e.message, contains('Connection reset by peer'));
        expect(files.trace.toString(), contains('upload (sending the file) failed'));
        expect(files.trace.toString(), isNot(contains('upload_id')));
      }
    });

    test('a key error during upload stays an HTTP error (points at Settings)', () async {
      final adapter = FakeAdapter({
        '$geminiUploadBase/files': geminiReply({
          'error': {'message': 'API key not valid'},
        }, status: 403),
      });
      final files = GeminiFiles('k', dio: fakeDio(adapter), trace: AiTrace(echo: false));
      await expectLater(
        files.upload(path, 'audio/webm'),
        throwsA(isA<LlmError>().having((e) => (e.kind, e.statusCode), 'kind', (LlmErrorKind.http, 403))),
      );
    });
  });

  group('dropped connections: one try per call, always traced (the Retrier retries)', () {
    final retrier = Retrier(sleep: (_) async {}, random: Random(1));
    test('generate: aborted once, then answered', () async {
      var n = 0;
      final adapter = FakeAdapter({
        generateUrl: (req) => n++ == 0 ? throw aborted(req) : geminiReply(textReply('{"ok":1}'))(req),
      });
      final c = GeminiNativeClient(ai, dio: fakeDio(adapter), trace: AiTrace(echo: false));
      expect(await retrier.run(() => c.chatJson(messages), who: 'Google', trace: c.trace), '{"ok":1}');
      expect(adapter.requests, hasLength(2));
      final t = c.trace.toString();
      expect(t, contains('generate failed after'));
      expect(t, contains('Software caused connection abort'));
      expect(t, contains('retry 2/3'));
      expect(t, contains('generate -> HTTP 200'));
    });

    test('generate: aborted: one try, a dropped network error (the Retrier decides)', () async {
      final adapter = FakeAdapter({generateUrl: (req) => throw aborted(req)});
      final c = GeminiNativeClient(ai, dio: fakeDio(adapter), trace: AiTrace(echo: false));
      await expectLater(
        c.chatJson(messages),
        throwsA(
          isA<LlmError>()
              .having((e) => e.kind, 'kind', LlmErrorKind.network)
              .having((e) => e.dropped, 'dropped', isTrue),
        ),
      );
      expect(adapter.requests, hasLength(1));
    });

    test('generate: a timeout is not retried', () async {
      final adapter = FakeAdapter({generateUrl: fails(DioExceptionType.receiveTimeout)});
      final c = GeminiNativeClient(ai, dio: fakeDio(adapter), trace: AiTrace(echo: false));
      await expectLater(c.chatJson(messages), throwsA(isA<LlmError>()));
      expect(adapter.requests, hasLength(1));
    });

    test('generate: a non-Dio exception still leaves the in-progress call and its failure in the trace', () async {
      final dio = ThrowingDio(const SocketException('Software caused connection abort'));
      final c = GeminiNativeClient(
        ai,
        dio: dio,
        trace: AiTrace(secrets: ['secret-key'], echo: false),
      );
      await expectLater(
        c.chatJson(messages),
        throwsA(isA<LlmError>().having((e) => e.kind, 'kind', LlmErrorKind.network)),
      );
      expect(dio.calls, 1, reason: 'the client tries once; retries are the Retrier\'s');
      final t = c.trace.toString();
      expect(t, contains('generate POST'));
      expect(t, contains('generate failed after'));
      expect(t, contains('SocketException'));
      expect(t, isNot(contains('secret-key')));
    });

    test('a non-drop exception is traced and not retried', () async {
      final dio = ThrowingDio(StateError('boom'));
      final c = GeminiNativeClient(ai, dio: dio, trace: AiTrace(echo: false));
      await expectLater(c.chatJson(messages), throwsA(isA<LlmError>()));
      expect(dio.calls, 1);
      expect(c.trace.toString(), contains('StateError'));
    });

    group('upload', () {
      late Directory tmp;
      late String path;
      setUp(() {
        tmp = Directory.systemTemp.createTempSync('sousbro-drop-test-');
        path = '${tmp.path}/video.mp4';
        File(path).writeAsBytesSync(List.filled(100, 7));
      });
      tearDown(() => tmp.deleteSync(recursive: true));

      const uploadUrl = 'https://generativelanguage.googleapis.com/upload/v1beta/files?upload_id=xyz';
      Route start() =>
          (_) => ResponseBody.fromString(
            '{}',
            200,
            headers: {
              'x-goog-upload-url': [uploadUrl],
            },
          );

      test('aborted while sending: the Retrier starts it again and it succeeds', () async {
        var n = 0;
        final adapter = FakeAdapter({
          '$geminiUploadBase/files': start(),
          uploadUrl: (req) => n++ == 0
              ? throw aborted(req)
              : geminiReply({
                  'file': {'name': 'files/abc', 'uri': 'https://g/files/abc', 'state': 'ACTIVE'},
                })(req),
        });
        final files = GeminiFiles('k', dio: fakeDio(adapter), trace: AiTrace(echo: false));
        expect(await retrier.run(() => files.upload(path, 'video/mp4'), who: 'Google', trace: files.trace), (
          name: 'files/abc',
          uri: 'https://g/files/abc',
        ));
        expect(adapter.requests.map((r) => r.uri.path), [
          '/upload/v1beta/files',
          '/upload/v1beta/files',
          '/upload/v1beta/files',
          '/upload/v1beta/files',
        ]);
        final t = files.trace.toString();
        expect(t, contains('upload (sending the file) failed'));
        expect(t, contains('retry 2/3'));
        expect(t, isNot(contains('upload_id')));
      });

      test('aborted: one try, an upload error', () async {
        final adapter = FakeAdapter({'$geminiUploadBase/files': start(), uploadUrl: (req) => throw aborted(req)});
        final files = GeminiFiles('k', dio: fakeDio(adapter), trace: AiTrace(echo: false));
        await expectLater(
          files.upload(path, 'video/mp4'),
          throwsA(isA<LlmError>().having((e) => e.kind, 'kind', LlmErrorKind.upload)),
        );
        expect(adapter.requests.where((r) => r.uri.toString() == uploadUrl), hasLength(1));
      });

      test('a non-Dio exception: traced with its phase, reported as an upload failure', () async {
        final dio = ThrowingDio(const SocketException('Software caused connection abort'));
        final files = GeminiFiles('k', dio: dio, trace: AiTrace(echo: false));
        await expectLater(
          files.upload(path, 'video/mp4'),
          throwsA(isA<LlmError>().having((e) => e.kind, 'kind', LlmErrorKind.upload)),
        );
        final t = files.trace.toString();
        expect(t, contains('upload start POST'));
        expect(t, contains('upload (starting the upload) failed'));
        expect(t, contains('SocketException'));
      });
    });
  });
}
