import 'dart:async';

import 'package:dio/dio.dart';

import '../data/recipe.dart';

/// Where an import is. The sheet renders one of these at a time.
sealed class ImportState {
  const ImportState();
  bool get isFinal => false;
}

class ImportStarting extends ImportState {
  const ImportStarting();
}

class ImportInProgress extends ImportState {
  const ImportInProgress({required this.jobId, required this.queued, this.progress});
  final String jobId;
  final bool queued;
  final String? progress; // server's free-text stage, e.g. "fetching"
}

class ImportSucceeded extends ImportState {
  const ImportSucceeded(this.recipe);
  final Recipe recipe; // carries extractionMethod
  @override
  bool get isFinal => true;
}

/// Every non-ok ending, with a message meant for people, not logs.
class ImportFailed extends ImportState {
  const ImportFailed(this.kind, this.message, {this.detail});
  final ImportFailure kind;
  final String message;
  final String? detail; // server's reason, shown small
  @override
  bool get isFinal => true;
}

class ImportCancelled extends ImportState {
  const ImportCancelled();
  @override
  bool get isFinal => true;
}

enum ImportFailure {
  invalidUrl,
  robotsDisallowed,
  tooLarge,
  siteUnreachable,
  queueDown,
  serverUnreachable,
  jobExpired,
  needsLlmFallback,
  blocked,
  failed,
}

/// Maps an HTTP / job error code to a friendly failure.
ImportFailed failureForCode(int? code, {String? detail}) => switch (code) {
  400 => ImportFailed(ImportFailure.invalidUrl, "That link doesn't look like something we can import.", detail: detail),
  403 => ImportFailed(
    ImportFailure.robotsDisallowed,
    "This site asks automated tools not to read its pages, so SousBro won't fetch it.",
    detail: detail,
  ),
  413 => ImportFailed(ImportFailure.tooLarge, 'That page is too large to import.', detail: detail),
  // 502 is reserved for network errors and timeouts on the server side.
  502 => ImportFailed(
    ImportFailure.siteUnreachable,
    "Couldn't reach that site. Check the link, or try again in a minute.",
    detail: detail,
  ),
  503 => ImportFailed(
    ImportFailure.queueDown,
    "Your SousBro server is up but its job queue (Redis) isn't running.",
    detail: detail,
  ),
  404 => ImportFailed(
    ImportFailure.jobExpired,
    'The import job was lost (it expired or the server restarted). Please try again.',
    detail: detail,
  ),
  _ => ImportFailed(ImportFailure.failed, "The import didn't finish. Please try again.", detail: detail),
};

const serverUnreachableMessage =
    "Can't reach your SousBro server. Check the server URL in Settings, and that the server is running.";

/// Talks to the import service: POST /import, then polls GET /jobs/{id}.
class ImportClient {
  ImportClient(this._dio, {this.pollInterval = const Duration(seconds: 2), this.maxPollErrors = 3});

  final Dio _dio;
  final Duration pollInterval;

  /// Consecutive network errors while polling before giving up.
  final int maxPollErrors;

  /// GET /health. Returns null when healthy, else a friendly message.
  Future<String?> checkHealth() async {
    try {
      await _dio.get<Object?>('/health');
      return null;
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == null) return serverUnreachableMessage;
      return failureForCode(code).message;
    }
  }

  /// Starts an import. The work begins in a microtask, so listeners attached right away see
  /// every state; [ImportRun.current] is [ImportStarting] until then.
  ImportRun start(String url) {
    final run = ImportRun._(this, url);
    scheduleMicrotask(run._run);
    return run;
  }
}

/// One running import. Listen to [states]; call [cancel] to stop polling (client side only: the
/// server has no cancel endpoint yet, see docs/BACKLOG.md).
class ImportRun {
  ImportRun._(this._client, this.url);

  final ImportClient _client;
  final String url;
  final _controller = StreamController<ImportState>.broadcast();
  final _cancelToken = CancelToken();
  final _cancelled = Completer<void>();
  ImportState _last = const ImportStarting();

  Stream<ImportState> get states => _controller.stream;
  ImportState get current => _last;
  bool get isCancelled => _cancelled.isCompleted;

  void cancel() {
    if (isCancelled || _last.isFinal) return;
    _cancelled.complete();
    _cancelToken.cancel();
    _emit(const ImportCancelled());
  }

  void _emit(ImportState s) {
    if (_controller.isClosed) return;
    _last = s;
    _controller.add(s);
    if (s.isFinal) _controller.close();
  }

  Future<void> _run() async {
    final dio = _client._dio;
    String jobId;
    try {
      final res = await dio.post<Map<String, dynamic>>('/import', data: {'url': url}, cancelToken: _cancelToken);
      jobId = res.data!['job_id'] as String;
    } on DioException catch (e) {
      if (!isCancelled) _emit(_fromDioError(e));
      return;
    }

    var errors = 0;
    while (!isCancelled) {
      try {
        final res = await dio.get<Map<String, dynamic>>('/jobs/$jobId', cancelToken: _cancelToken);
        errors = 0;
        if (isCancelled) return;
        final state = _fromJob(res.data!);
        _emit(state);
        if (state.isFinal) return;
      } on DioException catch (e) {
        if (isCancelled) return;
        if (e.response == null && ++errors < _client.maxPollErrors) {
          // transient network blip: keep polling
        } else {
          _emit(_fromDioError(e));
          return;
        }
      }
      await Future.any([Future<void>.delayed(_client.pollInterval), _cancelled.future]);
    }
  }

  ImportState _fromJob(Map<String, dynamic> job) {
    final jobId = job['job_id'] as String;
    switch (job['status']) {
      case 'queued':
        return ImportInProgress(jobId: jobId, queued: true, progress: job['progress'] as String?);
      case 'running':
        return ImportInProgress(jobId: jobId, queued: false, progress: job['progress'] as String?);
      case 'failed':
        final error = job['error'] as Map<String, dynamic>?;
        return failureForCode(error?['code'] as int?, detail: error?['detail'] as String?);
      case 'done':
        return _fromResult(job['result'] as Map<String, dynamic>?);
      default:
        return failureForCode(null, detail: 'unknown job status: ${job['status']}');
    }
  }

  static ImportState _fromResult(Map<String, dynamic>? result) {
    switch (result?['status']) {
      case 'ok':
        try {
          return ImportSucceeded(
            Recipe.fromJson(
              result!['recipe'] as Map<String, dynamic>,
              extractionMethod: result['extraction_method'] as String?,
            ),
          );
        } on Object catch (e) {
          return failureForCode(null, detail: 'unreadable recipe: $e');
        }
      case 'needs_llm_fallback':
        return ImportFailed(
          ImportFailure.needsLlmFallback,
          "We couldn't find a recipe on this page, and your server has no AI model set up to read it.",
          detail: result!['reason'] as String?,
        );
      case 'blocked':
        // The server's reason says why (login, private, age or audience restriction, bot
        // protection) and what to do, so it is the message.
        final http = result!['http_status'];
        final reason = (result['reason'] as String?)?.trim();
        return ImportFailed(
          ImportFailure.blocked,
          (reason == null || reason.isEmpty) ? "The site wouldn't let your SousBro server in." : reason,
          detail: http == null ? null : 'HTTP $http',
        );
      default:
        return failureForCode(null, detail: 'empty import result');
    }
  }

  static ImportFailed _fromDioError(DioException e) {
    final res = e.response;
    if (res == null) return const ImportFailed(ImportFailure.serverUnreachable, serverUnreachableMessage);
    final data = res.data;
    final detail = data is Map ? data['detail']?.toString() : null;
    return failureForCode(res.statusCode, detail: detail);
  }
}
