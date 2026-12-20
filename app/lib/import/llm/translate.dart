/// Recipe translation through the importer's AI chain (same retries, fallbacks and cost rules).
/// The model only translates text: quantities and units are kept from the original, and each
/// translated ingredient line goes through the ingredient parser again.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../data/recipe.dart';
import '../../data/translation.dart';
import '../../settings/ai_settings.dart';
import '../ingredients.dart';
import 'ai_chain.dart';
import 'client.dart';
import 'prompts.dart';
import 'retry.dart';
import 'trace.dart';

const _maxErrorChars = 1500;

class TranslateError implements Exception {
  const TranslateError(this.message, {this.ai = false});
  final String message;

  /// The AI provider failed (not the reply's shape).
  final bool ai;

  @override
  String toString() => message;
}

/// What the model gets: the recipe's text only, flattened (no quantities or units).
Map<String, Object?> translationInput(Recipe r) => {
  'title': r.title,
  'description': r.description,
  'notes': r.notes,
  'groups': [for (final g in r.ingredientGroups) g.name],
  'ingredients': [
    for (final g in r.ingredientGroups)
      for (final i in g.items) {'item': i.item, 'note': i.note},
  ],
  'steps': [for (final s in r.steps) s.text],
};

/// Checks the model's reply against the input's shape. Throws a [FormatException] listing every
/// problem (sent back to the model once).
Map<String, Object?> validateTranslation(Object? data, Map<String, Object?> input) {
  if (data is! Map) throw const FormatException('the reply must be a JSON object');
  final errors = <String>[];
  String? text(String key, {required bool nullable}) {
    final v = data[key];
    if (v == null) {
      if (!nullable) errors.add('"$key" must be a non-empty string');
      return null;
    }
    if (v is! String || (!nullable && v.trim().isEmpty)) {
      errors.add('"$key" must be a ${nullable ? 'string or null' : 'non-empty string'}');
      return null;
    }
    return v;
  }

  List<Object?> list(String key) {
    final v = data[key];
    final want = (input[key]! as List).length;
    if (v is! List) {
      errors.add('"$key" must be a list of $want entries');
      return const [];
    }
    if (v.length != want) errors.add('"$key" must have exactly $want entries, not ${v.length}');
    return v;
  }

  final out = <String, Object?>{
    'title': text('title', nullable: false),
    // Only what the original has is translated; an invented description or note is dropped.
    'description': input['description'] == null ? null : text('description', nullable: true),
    'notes': input['notes'] == null ? null : text('notes', nullable: true),
  };
  final groups = <String?>[];
  for (final (i, g) in list('groups').indexed) {
    if (g == null || g is String) {
      groups.add(g as String?);
    } else {
      errors.add('groups[$i] must be a string or null');
    }
  }
  final items = <Map<String, Object?>>[];
  for (final (i, it) in list('ingredients').indexed) {
    if (it is Map && it['item'] is String && (it['item'] as String).trim().isNotEmpty && it['note'] is String?) {
      items.add({'item': it['item'], 'note': it['note']});
    } else {
      errors.add('ingredients[$i] must be {"item": non-empty string, "note": string or null}');
    }
  }
  final steps = <String>[];
  for (final (i, st) in list('steps').indexed) {
    if (st is String && st.trim().isNotEmpty) {
      steps.add(st);
    } else {
      errors.add('steps[$i] must be a non-empty string');
    }
  }
  out
    ..['groups'] = groups
    ..['ingredients'] = items
    ..['steps'] = steps;
  if (errors.isNotEmpty) throw FormatException(errors.join('\n'));
  return out;
}

String _qty(double q) => q == q.roundToDouble() ? '${q.toInt()}' : '$q';

/// The translated ingredient: [original]'s quantity and unit, the translated [item] and [note].
/// The line is rebuilt and parsed again; the parser's item and note are used only when it reads
/// the same quantity and unit back, and the original's quantity and unit are always kept.
Ingredient rebuildIngredient(Ingredient original, String item, String? note) {
  final item_ = item.trim();
  final note_ = note?.trim();
  final head = [
    if (original.quantity case final q?)
      original.quantityMax == null ? _qty(q) : '${_qty(q)}-${_qty(original.quantityMax!)}',
    ?original.unit,
  ].join(' ');
  final line = [if (head.isNotEmpty) head, item_].join(' ') + (note_ == null || note_.isEmpty ? '' : ', $note_');
  final unparsed = original.quantity == null && original.unit == null && original.item == original.raw;
  final parsed = parseIngredient(line);
  final sameAmount =
      parsed.quantity == original.quantity &&
      parsed.quantityMax == original.quantityMax &&
      parsed.unit == original.unit;
  final useParsed = !unparsed && sameAmount && parsed.item.trim().isNotEmpty;
  return Ingredient(
    raw: line,
    quantity: original.quantity,
    quantityMax: original.quantityMax,
    unit: original.unit,
    item: unparsed ? line : (useParsed ? parsed.item : item_),
    note: unparsed ? null : (useParsed ? parsed.note : (note_ == null || note_.isEmpty ? null : note_)),
  );
}

/// Asks [llm] for [r] in [lang]: strict JSON, validated, retried once with the errors.
Future<RecipeTranslation> translateRecipe(
  ChatJsonClient llm,
  Recipe r,
  TranslationLanguage lang, {
  CancelToken? cancelToken,
  DateTime? now,
}) async {
  final input = translationInput(r);
  final messages = <Map<String, String>>[
    {'role': 'system', 'content': translateSystemPrompt(lang.name)},
    {'role': 'user', 'content': translateUserMessage(jsonEncode(input))},
  ];
  Map<String, Object?>? out;
  for (var attempt = 0; attempt < 2; attempt++) {
    final String reply;
    try {
      reply = await llm.chatJson(messages, cancelToken: cancelToken);
    } on LlmError catch (e) {
      throw TranslateError('AI error: ${e.message}', ai: true);
    }
    try {
      out = validateTranslation(jsonDecode(reply), input);
      break;
    } on FormatException catch (e) {
      var error = e.message;
      if (error.length > _maxErrorChars) error = error.substring(0, _maxErrorChars);
      if (attempt == 1) throw TranslateError('The translation was invalid after a retry: ${error.split('\n').first}');
      messages
        ..add({'role': 'assistant', 'content': reply})
        ..add({'role': 'user', 'content': retryMessage(error)});
    }
  }
  final o = out!;
  final items = (o['ingredients']! as List).cast<Map<String, Object?>>();
  var k = 0;
  String? orNull(Object? s) => s is String && s.trim().isNotEmpty ? s.trim() : null;
  return RecipeTranslation(
    lang: lang.code,
    title: (o['title']! as String).trim(),
    description: orNull(o['description']),
    notes: orNull(o['notes']),
    groupNames: [for (final g in o['groups']! as List) orNull(g)],
    ingredients: [
      for (final g in r.ingredientGroups)
        [
          for (final i in g.items)
            () {
              final t = items[k++];
              return rebuildIngredient(i, t['item']! as String, t['note'] as String?);
            }(),
        ],
    ],
    steps: [for (final s in o['steps']! as List) (s as String).trim()],
    sourceHash: translationSourceHash(r),
    promptVersion: translatePromptVersion,
    createdAt: (now ?? DateTime.now()).toUtc(),
  );
}

/// How a translation ended.
sealed class TranslateOutcome {
  const TranslateOutcome();
}

class Translated extends TranslateOutcome {
  const Translated(this.translation, this.log);
  final RecipeTranslation translation;
  final ImportLog log;
}

/// No provider has a key: "Add a free API key in Settings".
class TranslateNeedsKey extends TranslateOutcome {
  const TranslateNeedsKey();
}

class TranslateFailed extends TranslateOutcome {
  const TranslateFailed(this.message, this.detail);
  final String message;

  /// The AI calls, for Details (never the key).
  final String detail;
}

/// Translates recipes with every provider the user has a key for, in fallback order, with the
/// importer's retries and cost rules ([AiSteps.text]). Settings are read fresh every time.
class RecipeTranslator {
  RecipeTranslator({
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

  Future<TranslateOutcome> translate(
    Recipe r,
    TranslationLanguage lang, {
    CancelToken? cancelToken,
    void Function(String stage)? onStage,
  }) async {
    final chain = await loadChain();
    if (chain == null) return const TranslateNeedsKey();
    final log = ImportLog(secrets: [for (final c in chain.providers) c.apiKey])
      ..note('Translate to: ${lang.name} ($translatePromptVersion)')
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
      return Translated(await translateRecipe(client, r, lang, cancelToken: cancelToken), log);
    } on TranslateError catch (e) {
      return TranslateFailed(e.message, log.compose(e.message));
    }
  }
}
