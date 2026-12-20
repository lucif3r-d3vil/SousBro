import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// A canned answer, or a function of the request. Throw a [DioException] to simulate a network error.
typedef Route = FutureOr<ResponseBody> Function(RequestOptions request);

/// Dio adapter that serves [routes] (keyed by full URL) and records every request. Others get 404.
/// Tests never touch the network.
class FakeAdapter implements HttpClientAdapter {
  FakeAdapter([Map<String, Route>? routes]) : routes = routes ?? {};
  final Map<String, Route> routes;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    final route = routes[options.uri.toString()];
    if (route == null) return ResponseBody.fromString('', 404);
    return route(options);
  }

  @override
  void close({bool force = false}) {}
}

Dio fakeDio(FakeAdapter adapter) => Dio()..httpClientAdapter = adapter;

String fixture(String name) => File('test/fixtures/$name').readAsStringSync();

Route html(String body, {int status = 200, Map<String, String> headers = const {}}) =>
    (_) => ResponseBody.fromString(
      body,
      status,
      headers: {
        'content-type': ['text/html; charset=utf-8'],
        for (final e in headers.entries) e.key: [e.value],
      },
    );

Route status(int code, {Map<String, String> headers = const {}}) =>
    (_) => ResponseBody.fromString('', code, headers: {for (final e in headers.entries) e.key: [e.value]});

Route redirect(String location, [int code = 301]) => status(code, headers: {'location': location});

Route fails(DioExceptionType type) => (req) => throw DioException(requestOptions: req, type: type);

/// An OpenAI-style chat completion reply.
Route chatReply(String content) => (_) => ResponseBody.fromString(
  jsonEncode({
    'choices': [
      {
        'message': {'content': content},
      },
    ],
  }),
  200,
  headers: {
    'content-type': ['application/json'],
  },
);

/// Serves [replies] in order (one per call).
Route sequence(List<Route> replies) {
  var i = 0;
  return (req) => replies[i++](req);
}

/// Body of a recorded JSON POST.
Map<String, dynamic> jsonBody(RequestOptions r) => jsonDecode(r.data as String) as Map<String, dynamic>;
