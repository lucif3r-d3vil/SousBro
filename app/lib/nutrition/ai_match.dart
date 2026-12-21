/// AI help for ingredients the offline map can't match. One call per recipe, through the
/// importer's AI chain (same retries, fallbacks and cost rules). The model only picks an id from
/// each item's shortlist of the app's own foods, or null: it never supplies a number.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../import/llm/ai_chain.dart';
import '../import/llm/client.dart';
import '../import/llm/prompts.dart';
import '../import/llm/retry.dart';
import '../import/llm/trace.dart';
import '../settings/ai_settings.dart';
import 'foods.dart';

/// At most this many items go in one call (a recipe rarely has more unmatched lines).
const maxAiItems = 25;

class MatchItem {
  const MatchItem({required this.key, required this.ingredient, required this.candidates});

  /// The nutrition key the answer is stored under.
  final String key;

  /// The ingredient as written ("kokum", "हिंग").
  final String ingredient;
  final List<Food> candidates;
}

/// The items for one recipe: unmatched names with at least one candidate, each once.
List<MatchItem> matchItems(FoodTable table, Iterable<String> ingredientNames) {
  final out = <MatchItem>[];
  final seen = <String>{};
  for (final name in ingredientNames) {
    final key = nutritionKey(name);
    if (key.isEmpty || !seen.add(key)) continue;
    final candidates = table.shortlist(name);
    if (candidates.isEmpty) continue;
    out.add(MatchItem(key: key, ingredient: name, candidates: candidates));
    if (out.length == maxAiItems) break;
  }
  return out;
}

/// What the model gets: names and candidate ids only, no nutrition values.
Map<String, Object?> matchInput(List<MatchItem> items) => {
  'items': [
    for (final (n, it) in items.indexed)
      {
        'n': n + 1,
        'ingredient': it.ingredient,
        'candidates': [
          for (final f in it.candidates) {'id': f.id, 'food': f.name, 'usda': f.description},
        ],
      },
  ],
};

/// Checks the reply: exactly {"matches": [{"n", "id"}]}, every id from that item's shortlist
/// or null. Anything else (a number, an extra key, a made-up id) is a [FormatException], sent
/// back to the model once. Returns key -> food id (null = none fits).
Map<String, String?> validateMatches(Object? data, List<MatchItem> items) {
  if (data is! Map) throw const FormatException('the reply must be a JSON object');
  final errors = <String>[];
  final extra = data.keys.where((k) => k != 'matches').toList();
  if (extra.isNotEmpty) errors.add('only "matches" is allowed at the top level, not ${extra.join(', ')}');
  final list = data['matches'];
  if (list is! List) throw FormatException(['"matches" must be a list', ...errors].join('\n'));
  final out = <String, String?>{};
  for (final m in list) {
    if (m is! Map) {
      errors.add('each match must be an object {"n", "id"}');
      continue;
    }
    final keys = m.keys.toSet();
    if (!(keys.length == 2 && keys.contains('n') && keys.contains('id'))) {
      errors.add('each match has exactly "n" and "id", nothing else (got ${keys.join(', ')})');
      continue;
    }
    final n = m['n'];
    if (n is! int || n < 1 || n > items.length) {
      errors.add('"n" must be one of the item numbers 1..${items.length}');
      continue;
    }
    final item = items[n - 1];
    final id = m['id'];
    if (id != null && (id is! String || !item.candidates.any((f) => f.id == id))) {
      errors.add('item $n: "id" must be one of its candidate ids or null');
      continue;
    }
    out[item.key] = id as String?;
  }
  if (errors.isNotEmpty) throw FormatException(errors.join('\n'));
  return out;
}

class MatchError implements Exception {
  const MatchError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Asks [llm] for [items]: strict JSON, validated, retried once with the errors.
Future<Map<String, String?>> pickMatches(ChatJsonClient llm, List<MatchItem> items, {CancelToken? cancelToken}) async {
  final messages = <Map<String, String>>[
    {'role': 'system', 'content': nutritionMatchSystemPrompt},
    {'role': 'user', 'content': translateUserMessage(jsonEncode(matchInput(items)))},
  ];
  for (var attempt = 0; attempt < 2; attempt++) {
    final String reply;
    try {
      reply = await llm.chatJson(messages, cancelToken: cancelToken);
    } on LlmError catch (e) {
      throw MatchError('AI error: ${e.message}');
    }
    try {
      return validateMatches(jsonDecode(reply), items);
    } on FormatException catch (e) {
      if (attempt == 1) throw MatchError('The matches were invalid after a retry: ${e.message.split('\n').first}');
      messages
        ..add({'role': 'assistant', 'content': reply})
        ..add({'role': 'user', 'content': retryMessage(e.message)});
    }
  }
  throw StateError('unreachable');
}

sealed class MatchOutcome {
  const MatchOutcome();
}

class Matched extends MatchOutcome {
  const Matched(this.matches);
  final Map<String, String?> matches;
}

class MatchNeedsKey extends MatchOutcome {
  const MatchNeedsKey();
}

class MatchFailed extends MatchOutcome {
  const MatchFailed(this.message, this.detail);
  final String message;
  final String detail;
}

/// Runs [pickMatches] with every provider the user has a key for, in fallback order, with the
/// importer's retries and cost rules ([AiSteps.text]).
class NutritionMatcher {
  NutritionMatcher({
    required this.loadChain,
    ChatJsonClient Function(AiConfig config, AiTrace trace)? llmFactory,
    Retrier? retrier,
    Dio? catalogDio,
  }) : _llmFactory = llmFactory ?? ((config, trace) => LlmClient(config, trace: trace)),
       _retrier = retrier ?? Retrier(),
       _catalogDio = catalogDio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 10)));

  final Future<AiChain?> Function() loadChain;
  final ChatJsonClient Function(AiConfig config, AiTrace trace) _llmFactory;
  final Retrier _retrier;
  final Dio _catalogDio;

  Future<MatchOutcome> match(List<MatchItem> items, {CancelToken? cancelToken}) async {
    if (items.isEmpty) return const Matched({});
    final chain = await loadChain();
    if (chain == null) return const MatchNeedsKey();
    final log = ImportLog(secrets: [for (final c in chain.providers) c.apiKey])
      ..note('Nutrition match ($nutritionMatchPromptVersion), ${items.length} items')
      ..note('Provider and model: ${chain.describe()}');
    final client = FallbackChatClient(
      AiSteps(
        chain,
        trace: log.trace,
        textClient: _llmFactory,
        catalogDio: _catalogDio,
        cancelToken: cancelToken,
      ).text(),
      retrier: _retrier,
      trace: log.trace,
    );
    try {
      return Matched(await pickMatches(client, items, cancelToken: cancelToken));
    } on MatchError catch (e) {
      return MatchFailed(e.message, log.compose(e.message));
    }
  }
}
