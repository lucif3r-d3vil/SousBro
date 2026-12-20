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
  const ResultNeedsAiKey(this.sourceUrl, this.reason);
  final String sourceUrl;
  final String reason;
}

/// The site refused the phone: login, paywall, rate limit or bot protection.
class ResultBlocked extends ImportResult {
  const ResultBlocked(this.sourceUrl, this.httpStatus, this.reason);
  final String sourceUrl;
  final int? httpStatus;
  final String reason;
}

enum FailReason {
  invalidUrl,
  unreachable, // network error or timeout
  httpError, // 404, 500... (not a block)
  notHtml,
  tooLarge,
  noRecipe, // no recipe data, and the AI found none either
  aiError, // the AI call itself failed (key, quota, model, network)
  videoNotYet,
}

class ResultFailed extends ImportResult {
  const ResultFailed(this.reason, this.detail, {this.httpStatus});
  final FailReason reason;
  final String detail; // technical, shown behind "Details"
  final int? httpStatus;
}
