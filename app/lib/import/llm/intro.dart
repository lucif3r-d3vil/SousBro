/// "About this dish": a short AI-written intro and tips, through the importer's AI chain (same
/// retries, fallbacks and cost rules). The model gets the recipe as data only, and any number
/// it writes must already be in the recipe: an intro with an invented number is refused, a tip
/// with one is dropped.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../data/recipe.dart';
import '../../settings/ai_settings.dart';
import 'ai_chain.dart';
import 'client.dart';
import 'prompts.dart';
import 'retry.dart';
import 'trace.dart';

const _maxIntroChars = 700;
const _maxTipChars = 240;
const _maxTips = 3;

class IntroError implements Exception {
  const IntroError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// What the model gets: the recipe as data (lines as written, steps, times), nothing else.
Map<String, Object?> introInput(Recipe r) => {
  'title': r.title,
  'description': r.description,
  'cuisine': r.cuisine,
  'meal_type': r.mealType,
  'language': r.language,
  'servings': r.servings,
  'prep_min': r.prepMin,
  'cook_min': r.cookMin,
  'total_min': r.totalMin,
  'ingredients': [for (final g in r.ingredientGroups) ...g.items.map((i) => i.raw)],
  'steps': [for (final s in r.steps) s.text],
  'notes': r.notes,
};

const _vulgar = {'½': '1/2', '⅓': '1/3', '⅔': '2/3', '¼': '1/4', '¾': '3/4', '⅛': '1/8'};

const _numberWords = {
  'one': '1',
  'two': '2',
  'three': '3',
  'four': '4',
  'five': '5',
  'six': '6',
  'seven': '7',
  'eight': '8',
  'nine': '9',
  'ten': '10',
  'eleven': '11',
  'twelve': '12',
  'fifteen': '15',
  'twenty': '20',
  'thirty': '30',
  'forty': '40',
  'forty-five': '45',
  'fifty': '50',
  'sixty': '60',
  'hundred': '100',
  'dozen': '12',
};

final _numberPattern = RegExp(r'\d+(?:[.,/]\d+)?|\b(?:' + _numberWords.keys.join('|') + r')\b', caseSensitive: false);

String _canonical(String n) {
  final word = _numberWords[n.toLowerCase()];
  if (word != null) return word;
  final s = n.replaceAll(',', '.');
  if (s.contains('/')) return s;
  final d = double.tryParse(s);
  if (d == null) return s;
  return d == d.roundToDouble() ? '${d.toInt()}' : '$d';
}

/// The numbers in [text] ("4", "1/2", "four" -> "4"), canonical.
Set<String> numbersIn(String text) {
  var t = text;
  _vulgar.forEach((k, v) => t = t.replaceAll(k, ' $v '));
  // Devanagari digits count as digits.
  t = String.fromCharCodes(t.runes.map((c) => c >= 0x966 && c <= 0x96F ? c - 0x966 + 0x30 : c));
  return {for (final m in _numberPattern.allMatches(t)) _canonical(m[0]!)};
}

/// Every number the recipe has, as text or in its fields.
Set<String> recipeNumbers(Recipe r) {
  final input = introInput(r);
  return {
    ...numbersIn(jsonEncode(input)),
    for (final v in [r.servings, r.prepMin, r.cookMin, r.totalMin])
      if (v != null) _canonical('$v'),
    // "one pan", "one at a time": 1 is too common to police and never an invented amount.
    '1',
  };
}

/// Checks the model's reply. Throws a [FormatException] (sent back to the model once) when the
/// shape is wrong or the intro has a number that isn't in the recipe; tips with such a number
/// are dropped.
({String intro, List<String> tips, List<String> dropped}) validateIntro(Object? data, Set<String> allowed) {
  if (data is! Map) throw const FormatException('the reply must be a JSON object');
  final errors = <String>[];
  final intro = data['intro'];
  if (intro is! String || intro.trim().isEmpty) {
    errors.add('"intro" must be a non-empty string');
  } else if (intro.trim().length > _maxIntroChars) {
    errors.add('"intro" must be at most $_maxIntroChars characters');
  } else {
    final bad = numbersIn(intro).difference(allowed);
    if (bad.isNotEmpty) {
      errors.add('"intro" has numbers that are not in the recipe (${bad.join(', ')}): remove them');
    }
  }
  final tips = data['tips'];
  if (tips is! List || tips.any((t) => t is! String)) errors.add('"tips" must be a list of strings');
  if (errors.isNotEmpty) throw FormatException(errors.join('\n'));

  final kept = <String>[], dropped = <String>[];
  for (final t in (tips! as List).cast<String>()) {
    final tip = t.trim();
    if (tip.isEmpty) continue;
    if (tip.length > _maxTipChars || numbersIn(tip).difference(allowed).isNotEmpty) {
      dropped.add(tip);
    } else if (kept.length < _maxTips) {
      kept.add(tip);
    }
  }
  return (intro: (intro! as String).trim(), tips: kept, dropped: dropped);
}

/// Asks [llm] for [r]'s intro: strict JSON, validated, retried once with the errors.
Future<RecipeIntro> writeIntro(
  ChatJsonClient llm,
  Recipe r, {
  CancelToken? cancelToken,
  DateTime? now,
  String? model,
  void Function(String note)? onNote,
}) async {
  final allowed = recipeNumbers(r);
  final messages = <Map<String, String>>[
    {'role': 'system', 'content': introSystemPrompt},
    {'role': 'user', 'content': introUserMessage(jsonEncode(introInput(r)))},
  ];
  for (var attempt = 0; attempt < 2; attempt++) {
    final String reply;
    try {
      reply = await llm.chatJson(messages, cancelToken: cancelToken);
    } on LlmError catch (e) {
      throw IntroError('AI error: ${e.message}');
    }
    try {
      final out = validateIntro(jsonDecode(reply), allowed);
      for (final d in out.dropped) {
        onNote?.call('Tip dropped (number not in the recipe): $d');
      }
      return RecipeIntro(
        text: out.intro,
        tips: out.tips,
        model: model ?? (llm is FallbackChatClient ? llm.answeredBy : null),
        promptVersion: introPromptVersion,
        createdAt: (now ?? DateTime.now()).toUtc(),
      );
    } on FormatException catch (e) {
      if (attempt == 1) throw IntroError('The intro was invalid after a retry: ${e.message.split('\n').first}');
      messages
        ..add({'role': 'assistant', 'content': reply})
        ..add({'role': 'user', 'content': retryMessage(e.message)});
    }
  }
  throw StateError('unreachable');
}

sealed class IntroOutcome {
  const IntroOutcome();
}

class IntroWritten extends IntroOutcome {
  const IntroWritten(this.intro, this.log);
  final RecipeIntro intro;
  final ImportLog log;
}

/// No provider has a key: "Add a free API key in Settings".
class IntroNeedsKey extends IntroOutcome {
  const IntroNeedsKey();
}

class IntroFailed extends IntroOutcome {
  const IntroFailed(this.message, this.detail);
  final String message;

  /// The AI calls, for Details (never the key).
  final String detail;
}

/// Writes intros with every provider the user has a key for, in fallback order, with the
/// importer's retries and cost rules ([AiSteps.text]). Settings are read fresh every time.
class RecipeIntroWriter {
  RecipeIntroWriter({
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

  Future<IntroOutcome> write(Recipe r, {CancelToken? cancelToken, void Function(String stage)? onStage}) async {
    final chain = await loadChain();
    if (chain == null) return const IntroNeedsKey();
    final log = ImportLog(secrets: [for (final c in chain.providers) c.apiKey])
      ..note('About this dish ($introPromptVersion)')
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
      onStage: onStage,
    );
    try {
      final intro = await writeIntro(client, r, cancelToken: cancelToken, onNote: log.note);
      return IntroWritten(intro, log);
    } on IntroError catch (e) {
      return IntroFailed(e.message, log.compose(e.message));
    }
  }
}
