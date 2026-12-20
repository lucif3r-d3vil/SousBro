import 'package:dio/dio.dart';

import '../data/recipe.dart';
import '../data/translation.dart';
import 'llm/translate.dart';

/// What "Auto-translate new imports" produced for one import: a translation, or why not.
class AutoTranslation {
  const AutoTranslation({this.translation, this.message, this.detail});
  final RecipeTranslation? translation;

  /// Why it didn't work (shown on the Imports screen), with Details. The import still worked.
  final String? message;
  final String? detail;
}

/// Translates a just-imported recipe, or returns null when auto-translate is off or the recipe
/// is already in that language.
typedef AutoTranslate = Future<AutoTranslation?> Function(
  Recipe recipe,
  CancelToken cancelToken,
  void Function(String stage) onStage,
);

/// [AutoTranslate] for the import worker. [loadLanguage] reads the setting from disk every time.
AutoTranslate autoTranslateWith(RecipeTranslator translator, Future<String?> Function() loadLanguage) =>
    (recipe, cancelToken, onStage) async {
      final lang = languageFor(await loadLanguage());
      if (lang == null) return null;
      if (languageFor(recipe.language)?.code == lang.code) return null;
      onStage('translating to ${lang.name}');
      final out = await translator.translate(recipe, lang, cancelToken: cancelToken, onStage: onStage);
      return switch (out) {
        Translated(:final translation) => AutoTranslation(translation: translation),
        TranslateNeedsKey() => AutoTranslation(
          message: 'Not translated to ${lang.name}: add a free API key in Settings.',
          detail: 'Auto-translate to ${lang.name}: no AI provider has a key.\nAI calls:\nno AI calls made',
        ),
        TranslateFailed(:final detail) => AutoTranslation(
          message: "Couldn't translate to ${lang.name}. The recipe is kept in its original language.",
          detail: detail,
        ),
      };
    };
