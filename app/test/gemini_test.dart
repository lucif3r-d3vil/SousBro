import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/import/llm/client.dart';
import 'package:sousbro/import/llm/gemini.dart';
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

void main() {
  test('request: system instruction, media first on the first user turn, model role, JSON mode', () {
    final c = GeminiNativeClient(ai, media: const YoutubeMedia('https://www.youtube.com/watch?v=abcDEF12345'));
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

  test('inline audio is base64 with its MIME type; muxed video gets low fps', () {
    final audio = InlineMedia(Uint8List.fromList([1, 2, 3]), 'audio/m4a').toPart();
    expect(audio, {
      'inlineData': {'mimeType': 'audio/m4a', 'data': 'AQID'},
    });
    expect(const FileMedia('u', 'video/mp4').toPart()['videoMetadata'], {'fps': 0.2});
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
            : ResponseBody.fromString(jsonEncode({'name': 'files/abc', 'uri': 'https://g/files/abc', 'state': 'ACTIVE'}), 200),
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
      await expectLater(files.upload(path, 'audio/webm'), throwsA(isA<LlmError>()));
      expect(adapter.requests.last.method, 'DELETE');
    });
  });
}
