import 'dart:async';

import 'package:dio/dio.dart';

import '../data/recipe.dart';
import '../settings/ai_settings.dart';
import 'import_result.dart';
import 'llm/client.dart';
import 'share_url.dart';
import 'video/video_importer.dart';
import 'web.dart';

/// Where an import is. The sheet renders one of these at a time.
sealed class ImportState {
  const ImportState();
  bool get isFinal => false;
}

class ImportStarting extends ImportState {
  const ImportStarting();
}

class ImportInProgress extends ImportState {
  const ImportInProgress({this.stage});
  final String? stage; // e.g. "fetching page"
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
  final String? detail; // technical reason, shown small behind "Details"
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
  siteUnreachable,
  httpError,
  notHtml,
  tooLarge,
  noRecipe,
  needsAiKey,
  blocked,
  aiError,
  videoTooLong,
  videoNeedsGemini,
  videoUnavailable,
  failed,
}

const needsAiKeyMessage =
    "This page has no recipe data, so SousBro needs AI to read it. Add a free API key in Settings.";
const videoNeedsAiKeyMessage = 'SousBro needs AI to read a video. Add a free API key in Settings.';

/// The friendly state for an importer result.
ImportState stateForResult(ImportResult result) => switch (result) {
  ResultOk(:final recipe) => ImportSucceeded(recipe),
  ResultNeedsAiKey(:final reason, :final video) => ImportFailed(
    ImportFailure.needsAiKey,
    video ? videoNeedsAiKeyMessage : needsAiKeyMessage,
    detail: reason,
  ),
  ResultBlocked(:final reason, message: final message?) => ImportFailed(ImportFailure.blocked, message, detail: reason),
  ResultBlocked(:final reason, :final httpStatus) => ImportFailed(
    ImportFailure.blocked,
    '${_blockedMessage(reason, httpStatus)} SousBro doesn\'t try to get around that. '
    'You can open the page in your browser instead.',
    detail: reason,
  ),
  ResultFailed(:final reason, :final detail, :final httpStatus) => ImportFailed(
    _failureKind(reason),
    _failedMessage(reason, httpStatus),
    detail: detail,
  ),
};

String _blockedMessage(String reason, int? status) => switch (status) {
  401 => 'This page needs a login.',
  402 => 'This recipe is behind a paywall.',
  429 => 'This site is limiting requests right now. Try again in a few minutes.',
  _ when reason == 'bot-wall page' => 'This site showed a bot check instead of the recipe.',
  _ => 'This site blocked the request (bot protection).',
};

ImportFailure _failureKind(FailReason r) => switch (r) {
  FailReason.invalidUrl => ImportFailure.invalidUrl,
  FailReason.unreachable => ImportFailure.siteUnreachable,
  FailReason.httpError => ImportFailure.httpError,
  FailReason.notHtml => ImportFailure.notHtml,
  FailReason.tooLarge => ImportFailure.tooLarge,
  FailReason.noRecipe => ImportFailure.noRecipe,
  FailReason.aiError ||
  FailReason.aiUnreachable ||
  FailReason.aiTimeout ||
  FailReason.aiUploadFailed => ImportFailure.aiError,
  FailReason.videoTooLong => ImportFailure.videoTooLong,
  FailReason.videoNeedsGemini => ImportFailure.videoNeedsGemini,
  FailReason.videoUnavailable => ImportFailure.videoUnavailable,
};

String _failedMessage(FailReason r, int? status) => switch (r) {
  FailReason.invalidUrl => "That link doesn't look like a web page we can import.",
  FailReason.unreachable => "Couldn't reach that site. Check your connection and the link, then try again.",
  FailReason.httpError when status == 404 || status == 410 => "That page doesn't exist anymore. Check the link.",
  FailReason.httpError => 'The site answered with an error${status == null ? '' : ' (HTTP $status)'}. Try again later.',
  FailReason.notHtml => "That link isn't a web page, so there's no recipe to read.",
  FailReason.tooLarge => 'That page is too large to import (over 5 MB).',
  FailReason.noRecipe => "We couldn't find a recipe on this page.",
  FailReason.aiError =>
    'Your AI provider returned an error${status == null ? '' : ' (HTTP $status)'}. '
        'Check your API key and model in Settings, or see Details.',
  FailReason.aiUnreachable =>
    "Couldn't reach your AI provider: the connection failed or was closed. Check your connection and try again.",
  FailReason.aiTimeout => 'Your AI provider took too long to answer. Try again; longer videos take longer to read.',
  FailReason.aiUploadFailed => 'Uploading the video to Gemini failed. Check your connection and try again.',
  FailReason.videoTooLong =>
    'This video is over $maxVideoMinutes minutes and its caption has no ingredient list, '
        'so SousBro would have to listen to all of it. Try a shorter video.',
  FailReason.videoNeedsGemini =>
    "The caption doesn't hold the recipe, and reading the video's audio needs a Gemini key. "
        'Switch the provider to Gemini in Settings (a free key is enough).',
  FailReason.videoUnavailable => "Couldn't read this video. It may have been removed, or the video engine "
      'may need an update (Settings > Update video engine).',
};

/// Runs imports on the device. Same state stream the old server client had, so the share sheet
/// and the paste flow render it unchanged.
class ImportService {
  ImportService({
    required this.web,
    required this.loadAi,
    this.video,
    LlmClient Function(AiConfig config)? llmFactory,
  }) : _llmFactory = llmFactory ?? LlmClient.new;

  final WebImporter web;

  /// Null where there's no video engine (tests, non-Android): video links then fail cleanly.
  final VideoImporter? video;

  /// The usable AI config, or null without a key. Read per import, so new keys apply right away.
  final Future<AiConfig?> Function() loadAi;
  final LlmClient Function(AiConfig config) _llmFactory;

  /// Starts an import. The work begins in a microtask, so listeners attached right away see
  /// every state; [ImportRun.current] is [ImportStarting] until then.
  ImportRun start(String url) {
    final run = ImportRun._(this, url);
    scheduleMicrotask(run._run);
    return run;
  }
}

/// One running import. Listen to [states]; [cancel] stops the fetch and any AI call.
class ImportRun {
  ImportRun._(this._service, this.url);

  final ImportService _service;
  final String url;
  final _controller = StreamController<ImportState>.broadcast();
  final _cancelToken = CancelToken();
  ImportState _last = const ImportStarting();

  Stream<ImportState> get states => _controller.stream;
  ImportState get current => _last;
  bool get isCancelled => _cancelToken.isCancelled;

  void cancel() {
    if (isCancelled || _last.isFinal) return;
    _cancelToken.cancel();
    _emit(const ImportCancelled());
  }

  void _emit(ImportState s) {
    if (_controller.isClosed) return;
    _last = s;
    _controller.add(s);
    if (s.isFinal) _controller.close();
  }

  void _stage(String stage) {
    if (!isCancelled) _emit(ImportInProgress(stage: stage));
  }

  Future<void> _run() async {
    if (isCancelled) return;
    final clean = cleanShareUrl(url);
    try {
      if (validateUrl(clean) == null) {
        _emit(stateForResult(ResultFailed(FailReason.invalidUrl, 'not an absolute http(s) URL: $url')));
        return;
      }
      _stage('starting');
      final ai = await _service.loadAi();
      if (isCancelled) return;
      if (detectVideoPlatform(clean) case final platform?) {
        final video = _service.video;
        final result = video == null
            ? ResultFailed(FailReason.videoUnavailable, 'no video engine on this platform')
            : await video.importUrl(clean, platform, ai: ai, cancelToken: _cancelToken, onStage: _stage);
        if (!isCancelled) _emit(stateForResult(result));
        return;
      }
      final result = await _service.web.importUrl(
        clean,
        llm: ai == null ? null : _service._llmFactory(ai),
        cancelToken: _cancelToken,
        onStage: _stage,
      );
      if (!isCancelled) _emit(stateForResult(result));
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel || isCancelled) return;
      _emit(ImportFailed(ImportFailure.failed, "The import didn't finish. Please try again.", detail: '$e'));
    } on Object catch (e) {
      if (isCancelled) return;
      _emit(ImportFailed(ImportFailure.failed, "The import didn't finish. Please try again.", detail: '$e'));
    }
  }
}
