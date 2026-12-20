import '../data/recipe.dart';

/// How an on-device import ended. [ImportService] turns this into an `ImportState` for the UI.
sealed class ImportResult {
  const ImportResult();
}

/// A recipe. [Recipe.extractionMethod] says how (schema | llm | video).
class ResultOk extends ImportResult {
  const ResultOk(this.recipe);
  final Recipe recipe;
}

/// The page needs AI (no recipe data, or a video) but no API key is set.
class ResultNeedsAiKey extends ImportResult {
  const ResultNeedsAiKey(this.sourceUrl, this.reason, {this.video = false});
  final String sourceUrl;
  final String reason;
  final bool video; // a video link: AI is always needed
}

/// The site refused the phone: login, paywall, rate limit or bot protection.
class ResultBlocked extends ImportResult {
  const ResultBlocked(this.sourceUrl, this.httpStatus, this.reason, {this.message});
  final String sourceUrl;
  final int? httpStatus;
  final String reason;

  /// The whole message for people, when the importer knows better than the HTTP status
  /// (video restrictions: private, age, login...).
  final String? message;
}

enum FailReason {
  invalidUrl,
  unreachable, // network error or timeout
  httpError, // 404, 500... (not a block)
  notHtml,
  tooLarge,
  noRecipe, // no recipe data, and the AI found none either
  aiError, // the AI call itself failed (key, quota, model, network)
  videoTooLong, // over the duration cap, and the caption has no ingredient list
  videoNeedsGemini, // the caption isn't enough and the provider can't read audio
  videoUnavailable, // removed, unsupported, or the video engine failed
}

class ResultFailed extends ImportResult {
  const ResultFailed(this.reason, this.detail, {this.httpStatus});
  final FailReason reason;
  final String detail; // technical, shown behind "Details"
  final int? httpStatus;
}
