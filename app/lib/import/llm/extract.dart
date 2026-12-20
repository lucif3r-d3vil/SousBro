/// LLM extraction: page text -> Recipe, validated and grounded in the source.
/// Port of the Python server's sousbro/llm/extract.py.
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:uuid/uuid.dart';

import '../../data/recipe.dart';
import '../ingredients.dart';
import 'client.dart';
import 'prompts.dart';

const maxUngroundedRatio = 0.30;
const _maxErrorChars = 2000;

/// Why the LLM path gave no recipe. [aiError] is the call itself failing (key, quota, network).
enum LlmFallbackKind { aiError, noRecipe }

class LlmFallback {
  const LlmFallback(this.kind, this.reason, {this.statusCode, this.errorKind});
  final LlmFallbackKind kind;
  final String reason;

  /// For [LlmFallbackKind.aiError]: network, timeout, upload, HTTP...
  final LlmErrorKind? errorKind;

  /// The provider's HTTP status for [LlmFallbackKind.aiError], when there was one.
  final int? statusCode;
}

// -- draft validation (what pydantic's RecipeDraft did) -----------------------------------

class DraftGroup {
  const DraftGroup(this.name, this.items);
  final String? name;
  final List<String> items;
}

/// What the model may fill in. Fields outside this are ignored, never trusted.
class RecipeDraft {
  RecipeDraft._();
  late final String title;
  String? description;
  double? servings;
  int? prepMin, cookMin, totalMin;
  late final List<DraftGroup> ingredientGroups;
  List<String> steps = const [], tags = const [], diet = const [];
  String? cuisine, mealType, author, language, notes;

  /// Validates [data]; throws [DraftError] listing every problem.
  factory RecipeDraft.validate(Object? data) {
    final errors = <String>[];
    final d = RecipeDraft._();
    if (data is! Map) throw const DraftError(['(root)\n  Input should be a valid dictionary']);

    String? str(String field, {bool required = false, bool nonEmpty = false}) {
      final v = data[field];
      if (v == null) {
        if (required) errors.add('$field\n  Field required');
        return null;
      }
      if (v is! String) {
        errors.add('$field\n  Input should be a valid string');
        return null;
      }
      final s = v.trim();
      if (nonEmpty && s.isEmpty) {
        errors.add('$field\n  String should have at least 1 character');
        return null;
      }
      return s;
    }

    num? number(String field, {required bool integer}) {
      final v = data[field];
      if (v == null) return null;
      num? n;
      if (v is num) {
        n = v;
      } else if (v is String) {
        n = num.tryParse(v.trim());
      }
      if (n == null || (integer && n != n.roundToDouble())) {
        errors.add('$field\n  Input should be a valid ${integer ? 'integer' : 'number'}');
        return null;
      }
      if (n < 0) {
        errors.add('$field\n  Input should be greater than or equal to 0');
        return null;
      }
      return n;
    }

    List<String>? strings(String field, Object? v, {bool nullAsEmpty = true, int minLength = 0}) {
      if (v == null && nullAsEmpty) return const [];
      if (v is! List) {
        errors.add('$field\n  Input should be a valid list');
        return null;
      }
      final out = <String>[];
      for (var i = 0; i < v.length; i++) {
        final item = v[i];
        if (item is! String || item.trim().isEmpty) {
          errors.add('$field.$i\n  ${item is String ? 'String should have at least 1 character' : 'Input should be a valid string'}');
          continue;
        }
        out.add(item.trim());
      }
      if (v.length < minLength) {
        errors.add('$field\n  List should have at least $minLength item after validation, not ${v.length}');
      }
      return out;
    }

    final title = str('title', required: true, nonEmpty: true);
    d.description = str('description');
    d.servings = number('servings', integer: false)?.toDouble();
    d.prepMin = number('prep_min', integer: true)?.toInt();
    d.cookMin = number('cook_min', integer: true)?.toInt();
    d.totalMin = number('total_min', integer: true)?.toInt();
    d.steps = strings('steps', data['steps']) ?? const [];
    d.tags = strings('tags', data['tags']) ?? const [];
    d.diet = strings('diet', data['diet']) ?? const [];
    d.cuisine = str('cuisine');
    d.mealType = str('meal_type');
    d.author = str('author');
    d.language = str('language');
    d.notes = str('notes');

    final rawGroups = data['ingredient_groups'];
    final groups = <DraftGroup>[];
    if (rawGroups == null) {
      errors.add('ingredient_groups\n  Field required');
    } else if (rawGroups is! List) {
      errors.add('ingredient_groups\n  Input should be a valid list');
    } else if (rawGroups.isEmpty) {
      errors.add('ingredient_groups\n  List should have at least 1 item after validation, not 0');
    } else {
      for (var i = 0; i < rawGroups.length; i++) {
        final g = rawGroups[i];
        if (g is! Map) {
          errors.add('ingredient_groups.$i\n  Input should be a valid dictionary');
          continue;
        }
        final name = g['name'];
        if (name != null && name is! String) errors.add('ingredient_groups.$i.name\n  Input should be a valid string');
        final items = strings('ingredient_groups.$i.items', g['items'], nullAsEmpty: false, minLength: 1);
        if (items != null && items.isNotEmpty) groups.add(DraftGroup(name is String ? name.trim() : null, items));
      }
    }

    if (errors.isNotEmpty) throw DraftError(errors);
    d.title = title!;
    d.ingredientGroups = groups;
    return d;
  }
}

class DraftError implements Exception {
  const DraftError(this.errors);
  final List<String> errors;
  @override
  String toString() =>
      '${errors.length} validation error${errors.length == 1 ? '' : 's'} for RecipeDraft\n${errors.join('\n')}';
}

// -- grounding --------------------------------------------------------------------------

/// NFKC compatibility folds that matter for recipe text (Dart has no built-in NFKC).
/// Fractions are handled by [normalizeFractions] first.
final Map<int, String> _nfkcFolds = {
  0x00A0: ' ', 0x1680: ' ', 0x202F: ' ', 0x205F: ' ', 0x3000: ' ', // spaces
  for (var c = 0x2000; c <= 0x200A; c++) c: ' ',
  0x00B5: '\u03BC', // micro sign -> mu
  0x2024: '.', 0x2025: '..', 0x2026: '...',
  0xFB00: 'ff', 0xFB01: 'fi', 0xFB02: 'fl', 0xFB03: 'ffi', 0xFB04: 'ffl', 0xFB05: 'st', 0xFB06: 'st',
  0x00B9: '1', 0x00B2: '2', 0x00B3: '3', 0x2070: '0',
  for (var c = 0x2074; c <= 0x2079; c++) c: '${c - 0x2070}',
  for (var c = 0x2080; c <= 0x2089; c++) c: '${c - 0x2080}',
  0x2150: '1/7', 0x2151: '1/9', 0x2152: '1/10', 0x2189: '0/3',
  0x2122: 'TM', 0x2116: 'No', 0x2103: '°C', 0x2109: '°F', 0x212A: 'K', 0x2126: '\u03A9',
  // fullwidth ASCII
  for (var c = 0xFF01; c <= 0xFF5E; c++) c: String.fromCharCode(c - 0xFEE0),
};

String _nfkc(String text) {
  final out = StringBuffer();
  for (final r in text.runes) {
    out.write(_nfkcFolds[r] ?? String.fromCharCode(r));
  }
  return out.toString();
}

final _punctOrSymbol = RegExp(r'[\p{P}\p{S}]', unicode: true);
final _ws = RegExp(r'\s+');

/// Lowercase, ascii fractions, punctuation -> space, collapsed whitespace.
String normalizeForMatch(String text) {
  final t = _nfkc(normalizeFractions(text)).replaceAll('\u2044', '/').toLowerCase();
  return t.replaceAll(_punctOrSymbol, ' ').trim().split(_ws).where((w) => w.isNotEmpty).join(' ');
}

bool _contained(String needle, String haystackNorm) {
  final norm = normalizeForMatch(needle);
  return norm.isNotEmpty && ' $haystackNorm '.contains(' $norm ');
}

// -- extraction -------------------------------------------------------------------------

/// Ask the LLM for a RecipeDraft, retry once on invalid output, then build a Recipe.
/// Returns a [Recipe] (extractionMethod set to [extractionMethod]) or an [LlmFallback].
///
/// [sourceAuthor], when given, replaces the author the model found.
/// grounded=true checks ingredient lines and the author against [pageText]
/// (video import can turn this off, since transcripts aren't verbatim).
Future<Object> extractRecipe(
  ChatJsonClient llm,
  String pageText,
  String sourceUrl, {
  String? sourcePlatform,
  String? imageUrl,
  String? sourceAuthor,
  bool grounded = true,
  String extractionMethod = 'llm',
  String system = systemPrompt,
  CancelToken? cancelToken,
}) async {
  final messages = <Map<String, String>>[
    {'role': 'system', 'content': system},
    {'role': 'user', 'content': userMessage(pageText, sourceUrl)},
  ];
  RecipeDraft? draft;
  for (var attempt = 0; attempt < 2; attempt++) {
    final String reply;
    try {
      reply = await llm.chatJson(messages, cancelToken: cancelToken);
    } on LlmError catch (e) {
      return LlmFallback(
        LlmFallbackKind.aiError,
        'LLM error: ${e.message}',
        statusCode: e.statusCode,
        errorKind: e.kind,
      );
    }
    try {
      final data = jsonDecode(reply);
      if (data is Map && data['error'] == 'no_recipe') {
        return const LlmFallback(LlmFallbackKind.noRecipe, 'LLM found no recipe in the page');
      }
      draft = RecipeDraft.validate(data);
      break;
    } on Object catch (e) {
      if (e is! FormatException && e is! DraftError) rethrow;
      var error = e is FormatException ? 'Invalid JSON: ${e.message}' : e.toString();
      if (error.length > _maxErrorChars) error = error.substring(0, _maxErrorChars);
      if (attempt == 1) {
        return LlmFallback(LlmFallbackKind.noRecipe, 'LLM output invalid after retry: ${error.split('\n').first}');
      }
      messages
        ..add({'role': 'assistant', 'content': reply})
        ..add({'role': 'user', 'content': retryMessage(error)});
    }
  }
  final d = draft!;

  var author = d.author;
  if (grounded) {
    final sourceNorm = normalizeForMatch(pageText);
    final lines = [for (final g in d.ingredientGroups) ...g.items];
    final missing = lines.where((l) => !_contained(l, sourceNorm)).length;
    if (missing > maxUngroundedRatio * lines.length) {
      return LlmFallback(
        LlmFallbackKind.noRecipe,
        '$missing of ${lines.length} ingredient lines not found in the page text',
      );
    }
    if (author != null && !_contained(author, sourceNorm)) author = null;
  }

  String? orNull(String? s) => (s == null || s.isEmpty) ? null : s;
  final now = DateTime.now().toUtc();
  return Recipe(
    id: const Uuid().v4(),
    title: d.title,
    description: orNull(d.description),
    servings: d.servings,
    prepMin: d.prepMin,
    cookMin: d.cookMin,
    totalMin: d.totalMin,
    ingredientGroups: [
      for (final g in d.ingredientGroups)
        IngredientGroup(name: orNull(g.name), items: [for (final i in g.items) parseIngredient(i)]),
    ],
    steps: [for (final s in d.steps) RecipeStep(text: s)],
    tags: d.tags,
    cuisine: orNull(d.cuisine),
    mealType: orNull(d.mealType),
    diet: d.diet,
    sourceUrl: sourceUrl,
    sourceAuthor: sourceAuthor ?? orNull(author),
    sourcePlatform: sourcePlatform,
    imageUrl: imageUrl,
    language: orNull(d.language),
    notes: orNull(d.notes),
    extractionMethod: extractionMethod,
    createdAt: now,
    updatedAt: now,
  );
}
