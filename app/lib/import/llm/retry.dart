import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';

import 'client.dart';
import 'trace.dart';

/// How AI calls are retried: exponential backoff with jitter, a few tries per model.
class RetryPolicy {
  const RetryPolicy({
    this.delays = const [Duration(seconds: 2), Duration(seconds: 5), Duration(seconds: 12)],
    this.maxTries = 3,
    this.jitter = 0.2,
    this.maxRetryAfter = const Duration(seconds: 60),
  });

  /// Waits before the 2nd, 3rd, ... try (the last one repeats if there are more tries).
  final List<Duration> delays;
  final int maxTries;

  /// ± this fraction of each delay, so many phones don't retry in step.
  final double jitter;

  /// A provider's Retry-After is respected up to this.
  final Duration maxRetryAfter;

  /// One try only (tests, and steps where a retry can't help).
  static const once = RetryPolicy(maxTries: 1);

  /// The wait after [triesDone] failed tries. [random] is in [0, 1).
  Duration waitAfter(int triesDone, {Duration? retryAfter, required double random}) {
    if (retryAfter != null) return retryAfter > maxRetryAfter ? maxRetryAfter : retryAfter;
    final base = delays[min(triesDone - 1, delays.length - 1)];
    final factor = 1 + jitter * (2 * random - 1);
    return Duration(milliseconds: (base.inMilliseconds * factor).round());
  }
}

/// Worth trying again: provider overload (429/500/503/504), timeouts and dropped connections.
/// Not a daily quota that is used up (a retry today can't help: the next model or provider can).
bool isRetryable(LlmError e) {
  final status = e.statusCode;
  if (status != null) return const {429, 500, 503, 504}.contains(status) && !isDailyQuota(e);
  return e.dropped || e.kind == LlmErrorKind.timeout || e.kind == LlmErrorKind.network || e.kind == LlmErrorKind.upload;
}

/// Gemini's free tier says "...PerDay..." in a 429 when the day's quota is gone.
bool isDailyQuota(LlmError e) =>
    e.statusCode == 429 && RegExp(r'per ?day|daily', caseSensitive: false).hasMatch(e.message);

typedef Sleep = Future<void> Function(Duration);

/// Runs one AI step with [policy]. [onRetry] gets "2/3"-style progress before each wait.
class Retrier {
  Retrier({this.policy = const RetryPolicy(), Sleep? sleep, Random? random})
    : _sleep = sleep ?? ((d) => Future<void>.delayed(d)),
      _random = random ?? Random();

  final RetryPolicy policy;
  final Sleep _sleep;
  final Random _random;

  Future<T> run<T>(
    Future<T> Function() attempt, {
    required String who,
    AiTrace? trace,
    CancelToken? cancelToken,
    void Function(String stage)? onRetry,
  }) async {
    for (var tries = 1; ; tries++) {
      try {
        return await attempt();
      } on LlmError catch (e) {
        if (tries >= policy.maxTries || !isRetryable(e)) rethrow;
        final wait = policy.waitAfter(tries, retryAfter: e.retryAfter, random: _random.nextDouble());
        trace?.add(
          '$who: ${e.statusCode == null ? e.kind.name : 'HTTP ${e.statusCode}'}, retry ${tries + 1}/${policy.maxTries} '
          'in ${formatElapsed(wait)}${e.retryAfter != null ? ' (Retry-After)' : ''}',
        );
        onRetry?.call('$who is busy, retrying (${tries + 1}/${policy.maxTries})');
        await _wait(wait, cancelToken);
      }
    }
  }

  Future<void> _wait(Duration d, CancelToken? cancelToken) async {
    if (cancelToken == null) return _sleep(d);
    await Future.any<void>([_sleep(d), cancelToken.whenCancel.then((_) {})]);
    if (cancelToken.isCancelled) {
      throw DioException.requestCancelled(requestOptions: RequestOptions(), reason: 'cancelled');
    }
  }
}

/// One way to run an AI step: a provider and model, opened only when reached (a video model may
/// need its own download first). [skip] says why it is not tried at all ("paid model").
class AiCandidate {
  const AiCandidate({required this.label, required this.who, this.open, this.skip});

  /// "Gemini gemini-3.8-flash", for Details.
  final String label;

  /// Who is busy, for "Google is busy, retrying (2/3)…".
  final String who;

  /// Builds the client; returns null (with a reason) when this candidate can't run after all.
  final Future<(ChatJsonClient?, String?)> Function()? open;
  final String? skip;
}

/// A [ChatJsonClient] that tries [candidates] in order, each with retries. The candidate that
/// answered is kept for the next call (extractRecipe's one validation retry). Every attempt
/// (provider, model, result) goes to [trace].
class FallbackChatClient implements ChatJsonClient {
  FallbackChatClient(this.candidates, {required this.retrier, required this.trace, this.onStage});

  final List<AiCandidate> candidates;
  final Retrier retrier;
  final AiTrace trace;
  final void Function(String stage)? onStage;

  int _index = 0;
  ChatJsonClient? _client;

  /// The label of the candidate that answered last, if any.
  String? answeredBy;

  @override
  Future<String> chatJson(List<Map<String, String>> messages, {CancelToken? cancelToken}) async {
    LlmError? last;
    while (_index < candidates.length) {
      final c = candidates[_index];
      if (_client == null) {
        if (c.skip != null || c.open == null) {
          trace.add('attempt ${c.label}: skipped: ${c.skip ?? 'not available'}');
          _index++;
          continue;
        }
        if (_index > 0) onStage?.call('trying ${c.label}');
        final ChatJsonClient? client;
        final String? why;
        try {
          (client, why) = await c.open!();
        } on LlmError catch (e) {
          // e.g. the upload for this model failed (after its own retries)
          trace.add(
            'attempt ${c.label}: failed to start (${e.statusCode != null ? 'HTTP ${e.statusCode}' : e.kind.name})',
          );
          last = e;
          _index++;
          continue;
        }
        if (client == null) {
          trace.add('attempt ${c.label}: skipped: ${why ?? 'not available'}');
          _index++;
          continue;
        }
        _client = client;
      }
      try {
        final r = await retrier.run(
          () => _client!.chatJson(messages, cancelToken: cancelToken),
          who: c.who,
          trace: trace,
          cancelToken: cancelToken,
          onRetry: onStage,
        );
        trace.add('attempt ${c.label}: answered');
        answeredBy = c.label;
        return r;
      } on LlmError catch (e) {
        trace.add('attempt ${c.label}: failed (${e.statusCode != null ? 'HTTP ${e.statusCode}' : e.kind.name})');
        last = e;
        _client = null;
        _index++;
      }
    }
    throw last ?? const LlmError('no AI model could do this step', kind: LlmErrorKind.response);
  }
}
