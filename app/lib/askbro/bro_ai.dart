/// "New ideas from Bro": up to 3 dish ideas, then a full recipe only when the user taps one.
/// Both go through the importer's AI chain (retries, fallbacks, cost rules). Replies are strict
/// JSON, validated and retried once; quantities come from the ingredient parser; every recipe
/// is checked offline against the diet and the avoid list (regenerated once on a break, then a
/// warning). Nutrition is never taken from the model: the app estimates it locally.
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:uuid/uuid.dart';

import '../data/recipe.dart';
import '../import/ingredients.dart';
import '../import/llm/ai_chain.dart';
import '../import/llm/client.dart';
import '../import/llm/extract.dart';
import '../import/llm/prompts.dart';
import '../import/llm/retry.dart';
import '../import/llm/trace.dart';
import '../settings/ai_settings.dart';
import 'ask_query.dart';
import 'ingredient_rules.dart';

/// How an AI-created recipe is stored: `extraction_method`, `source_platform`, no `source_url`.
const aiGeneratedMethod = 'ai_generated';
const aiGeneratedPlatform = 'sousbro-ai';

const _maxIdeas = 3;
const _maxTitle = 80;
const _maxLine = 160;

class BroIdea {
  const BroIdea({required this.title, required this.line, required this.why});
  final String title;
  final String line;
  final String why;
}

/// Health claims Bro must never make.
final healthClaim = RegExp(
  r'\b(healthy|healthier|healthiest|wholesome goodness|detox\w*|immun\w*|weight[- ]?loss|lose weight|'
  r'guilt[- ]?free|super ?foods?|heart[- ]healthy|good for (your |the )?(heart|health|gut|skin|digestion|body)|'
  r'boosts? (your )?(immunity|metabolism|energy|health)|cures?|heal(s|ing)?|nutritious|low[- ]?cal(orie)?s?|'
  r'fat[- ]burning|diabetic[- ]friendly|cleanse|anti[- ]?inflammatory|antioxidant\w*)\b',
  caseSensitive: false,
);

/// Validates an ideas reply. Ideas that break the diet, use something to avoid, repeat an
/// excluded title or claim health benefits are dropped (and listed in [dropped]); an empty
/// result is an error, so the caller retries once.
({List<BroIdea> ideas, List<String> dropped}) validateIdeas(
  Object? data,
  AskQuery q, {
  Set<String> exclude = const {},
}) {
  if (data is! Map || data['ideas'] is! List) throw const FormatException('Expected {"ideas": [...]}');
  final errors = <String>[];
  final ideas = <BroIdea>[];
  final dropped = <String>[];
  final skip = {for (final t in exclude) t.trim().toLowerCase()};
  for (final (n, raw) in (data['ideas'] as List).indexed) {
    if (raw is! Map) {
      errors.add('ideas.$n: expected an object');
      continue;
    }
    String? field(String key, int max) {
      final v = raw[key];
      if (v is! String || v.trim().isEmpty) {
        errors.add('ideas.$n.$key: expected a non-empty string');
        return null;
      }
      if (v.trim().length > max) {
        errors.add('ideas.$n.$key: at most $max characters');
        return null;
      }
      return v.trim();
    }

    final title = field('title', _maxTitle);
    final line = field('line', _maxLine);
    final why = field('why', _maxLine);
    if (title == null || line == null || why == null) continue;
    final text = '$title ; $line';
    final problem = skip.contains(title.toLowerCase())
        ? 'already suggested'
        : dietViolation(text, q.diet) ??
              (avoidHit(text, q.avoid) != null ? 'uses ${avoidHit(text, q.avoid)}' : null) ??
              (healthClaim.hasMatch('$text ; $why') ? 'health claim' : null);
    if (problem != null) {
      dropped.add('$title ($problem)');
    } else if (ideas.length < _maxIdeas) {
      ideas.add(BroIdea(title: title, line: line, why: why));
    }
  }
  if (ideas.isEmpty) {
    if (errors.isNotEmpty) throw FormatException(errors.join('\n'));
    throw FormatException(
      dropped.isEmpty
          ? 'No ideas given: give 1 to 3.'
          : 'Every idea broke the rules: ${dropped.join('; ')}. Give different ideas.',
    );
  }
  return (ideas: ideas, dropped: dropped);
}

class BroError implements Exception {
  const BroError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Asks [llm] for up to 3 ideas: strict JSON, validated, retried once with the errors.
Future<List<BroIdea>> askIdeas(
  ChatJsonClient llm,
  AskQuery q, {
  List<String> staples = const [],
  Set<String> exclude = const {},
  CancelToken? cancelToken,
  void Function(String note)? onNote,
}) async {
  final data = {...q.toPromptJson(staples: staples), if (exclude.isNotEmpty) 'exclude_titles': exclude.toList()};
  final messages = <Map<String, String>>[
    {'role': 'system', 'content': askBroIdeasSystemPrompt},
    {'role': 'user', 'content': askUserMessage(jsonEncode(data))},
  ];
  for (var attempt = 0; attempt < 2; attempt++) {
    final String reply;
    try {
      reply = await llm.chatJson(messages, cancelToken: cancelToken);
    } on LlmError catch (e) {
      throw BroError('AI error: ${e.message}');
    }
    try {
      final out = validateIdeas(jsonDecode(reply), q, exclude: exclude);
      for (final d in out.dropped) {
        onNote?.call('Idea dropped: $d');
      }
      return out.ideas;
    } on FormatException catch (e) {
      if (attempt == 1) throw BroError("Bro's ideas were invalid after a retry: ${e.message.split('\n').first}");
      messages
        ..add({'role': 'assistant', 'content': reply})
        ..add({'role': 'user', 'content': retryMessage(e.message)});
    }
  }
  throw StateError('unreachable');
}

/// A generated recipe, plus what still breaks the user's rules after one regeneration.
class BroRecipe {
  const BroRecipe(this.recipe, {this.warnings = const []});
  final Recipe recipe;

  /// "Contains chicken (not vegetarian)", "Contains peanut oil (peanuts)". Empty when clean.
  final List<String> warnings;
}

/// Diet and avoid-list breaks in [r], checked offline with the local ingredient matcher.
List<String> recipeRuleBreaks(Recipe r, AskQuery q) {
  final out = <String>[];
  for (final i in [for (final g in r.ingredientGroups) ...g.items]) {
    final text = ingredientText(i);
    final diet = dietViolation(text, q.diet);
    if (diet != null) out.add('${i.item} ($diet)');
    final avoid = avoidHit(text, q.avoid);
    if (avoid != null) out.add('${i.item} (you avoid $avoid)');
  }
  final titleAvoid = avoidHit(r.title, q.avoid);
  if (titleAvoid != null) out.add('${r.title} (you avoid $titleAvoid)');
  return out.toSet().toList();
}

/// Removes sentences with a health claim from [text]. Null when nothing is left.
String? _withoutClaims(String? text) {
  if (text == null || !healthClaim.hasMatch(text)) return text;
  final kept = text.split(RegExp(r'(?<=[.!?])\s+')).where((s) => !healthClaim.hasMatch(s)).join(' ').trim();
  return kept.isEmpty ? null : kept;
}

Recipe _toRecipe(RecipeDraft d, AskQuery q, DateTime now) {
  String? orNull(String? s) => (s == null || s.trim().isEmpty) ? null : s.trim();
  return Recipe(
    id: const Uuid().v4(),
    title: d.title,
    description: _withoutClaims(orNull(d.description)),
    servings: d.servings ?? q.people?.toDouble(),
    prepMin: d.prepMin,
    cookMin: d.cookMin,
    totalMin: d.totalMin,
    ingredientGroups: [
      for (final g in d.ingredientGroups)
        IngredientGroup(name: orNull(g.name), items: [for (final i in g.items) parseIngredient(i)]),
    ],
    steps: [
      for (final s in d.steps)
        if (_withoutClaims(s) case final t?) RecipeStep(text: t),
    ],
    tags: d.tags.where((t) => !healthClaim.hasMatch(t)).toList(),
    cuisine: orNull(d.cuisine),
    mealType: orNull(d.mealType),
    diet: d.diet,
    language: 'en',
    notes: _withoutClaims(orNull(d.notes)),
    sourcePlatform: aiGeneratedPlatform,
    extractionMethod: aiGeneratedMethod,
    createdAt: now,
    updatedAt: now,
  );
}

/// Writes the full recipe for [idea]. Strict JSON in the draft shape, validated and retried
/// once; then checked against the diet and avoid list, regenerated once on a break, and
/// returned with warnings if it still breaks them.
Future<BroRecipe> writeBroRecipe(
  ChatJsonClient llm,
  AskQuery q,
  BroIdea idea, {
  List<String> staples = const [],
  CancelToken? cancelToken,
  DateTime? now,
  void Function(String note)? onNote,
}) async {
  final data = {
    ...q.toPromptJson(staples: staples),
    'dish': {'title': idea.title, 'about': idea.line},
  };
  final messages = <Map<String, String>>[
    {'role': 'system', 'content': askBroRecipeSystemPrompt},
    {'role': 'user', 'content': askUserMessage(jsonEncode(data))},
  ];

  Future<(Recipe, String)> once() async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final String reply;
      try {
        reply = await llm.chatJson(messages, cancelToken: cancelToken);
      } on LlmError catch (e) {
        throw BroError('AI error: ${e.message}');
      }
      try {
        final draft = RecipeDraft.validate(jsonDecode(reply));
        if (draft.steps.isEmpty) throw const DraftError(['steps\n  List should have at least 1 item']);
        return (_toRecipe(draft, q, (now ?? DateTime.now()).toUtc()), reply);
      } on Object catch (e) {
        if (e is! FormatException && e is! DraftError) rethrow;
        final error = e is FormatException ? 'Invalid JSON: ${e.message}' : e.toString();
        if (attempt == 1) throw BroError('The recipe was invalid after a retry: ${error.split('\n').first}');
        messages
          ..add({'role': 'assistant', 'content': reply})
          ..add({'role': 'user', 'content': retryMessage(error)});
      }
    }
    throw StateError('unreachable');
  }

  var (recipe, reply) = await once();
  var breaks = recipeRuleBreaks(recipe, q);
  if (breaks.isNotEmpty) {
    onNote?.call('Rule check failed, regenerating: ${breaks.join('; ')}');
    messages
      ..add({'role': 'assistant', 'content': reply})
      ..add({
        'role': 'user',
        'content':
            'This recipe breaks the hard rules: ${breaks.join('; ')}. Rewrite the whole recipe without '
            'them, in the same JSON shape.',
      });
    (recipe, reply) = await once();
    breaks = recipeRuleBreaks(recipe, q);
    if (breaks.isNotEmpty) onNote?.call('Still breaks the rules: ${breaks.join('; ')}');
  }
  return BroRecipe(recipe, warnings: breaks);
}

// -- outcomes and the chain ------------------------------------------------------------

sealed class BroOutcome<T> {
  const BroOutcome();
}

class BroOk<T> extends BroOutcome<T> {
  const BroOk(this.value, this.log);
  final T value;
  final ImportLog log;
}

/// No provider has a key: "Add a free API key in Settings".
class BroNeedsKey<T> extends BroOutcome<T> {
  const BroNeedsKey();
}

class BroFailed<T> extends BroOutcome<T> {
  const BroFailed(this.message, this.detail);
  final String message;

  /// The AI calls, for Details (never the key).
  final String detail;
}

/// Runs Bro's AI steps with every provider the user has a key for, in fallback order, with the
/// importer's retries and cost rules ([AiSteps.text]). Settings are read fresh every time.
class BroAi {
  BroAi({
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

  Future<BroOutcome<T>> _run<T>(
    String what,
    Future<T> Function(ChatJsonClient llm, ImportLog log) body, {
    CancelToken? cancelToken,
    void Function(String stage)? onStage,
  }) async {
    final chain = await loadChain();
    if (chain == null) return BroNeedsKey<T>();
    final log = ImportLog(secrets: [for (final c in chain.providers) c.apiKey])
      ..note(what)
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
      return BroOk(await body(client, log), log);
    } on BroError catch (e) {
      return BroFailed<T>(e.message, log.compose(e.message));
    }
  }

  Future<BroOutcome<List<BroIdea>>> ideas(
    AskQuery q, {
    List<String> staples = const [],
    Set<String> exclude = const {},
    CancelToken? cancelToken,
    void Function(String stage)? onStage,
  }) => _run(
    'Ask Bro ideas ($askBroIdeasPromptVersion)',
    (llm, log) => askIdeas(llm, q, staples: staples, exclude: exclude, cancelToken: cancelToken, onNote: log.note),
    cancelToken: cancelToken,
    onStage: onStage,
  );

  Future<BroOutcome<BroRecipe>> recipe(
    AskQuery q,
    BroIdea idea, {
    List<String> staples = const [],
    CancelToken? cancelToken,
    void Function(String stage)? onStage,
  }) => _run(
    'Ask Bro recipe ($askBroRecipePromptVersion)',
    (llm, log) => writeBroRecipe(llm, q, idea, staples: staples, cancelToken: cancelToken, onNote: log.note),
    cancelToken: cancelToken,
    onStage: onStage,
  );
}
