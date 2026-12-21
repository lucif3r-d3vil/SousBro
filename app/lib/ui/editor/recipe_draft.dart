import '../../data/recipe.dart';
import '../../import/ingredients.dart';

/// A mutable working copy of a recipe for the editor. Nothing touches the DB until [toRecipe]
/// is saved, so Discard is just dropping the draft.
class RecipeDraft {
  RecipeDraft.fromRecipe(this.base)
    : title = base.title,
      servings = _num(base.servings),
      prepMin = _num(base.prepMin),
      cookMin = _num(base.cookMin),
      totalMin = _num(base.totalMin),
      groups = [
        for (final g in base.ingredientGroups)
          DraftGroup(
            name: g.name ?? '',
            lines: [for (final i in g.items) DraftLine(i.raw, original: i)],
          ),
      ],
      steps = [for (final s in base.steps) DraftStep(s.text, timerSec: s.timerSec)],
      tags = [...base.tags],
      notes = base.notes ?? '',
      imagePath = base.imagePath;

  final Recipe base;
  String title;
  String servings;
  String prepMin;
  String cookMin;
  String totalMin;
  final List<DraftGroup> groups;
  final List<DraftStep> steps;
  final List<String> tags;
  String notes;
  String? imagePath;

  /// The edited recipe. Edited ingredient lines are re-parsed with the deterministic parser, so
  /// `raw` is always the text the user typed and quantity/unit/item follow it. Untouched lines
  /// keep their stored fields. Blank lines, steps and empty groups are dropped.
  Recipe toRecipe(DateTime now) {
    final ingredientGroups = <IngredientGroup>[];
    for (final g in groups) {
      final items = [
        for (final l in g.lines)
          if (l.text.trim().isNotEmpty)
            (l.original != null && l.original!.raw == l.text.trim()) ? l.original! : parseIngredient(l.text),
      ];
      final name = g.name.trim();
      if (items.isEmpty) continue;
      ingredientGroups.add(IngredientGroup(name: name.isEmpty ? null : name, items: items));
    }
    final notesText = notes.trim();
    return Recipe(
      id: base.id,
      title: title.trim().isEmpty ? base.title : title.trim(),
      description: base.description,
      servings: double.tryParse(servings.trim().replaceAll(',', '.')),
      prepMin: int.tryParse(prepMin.trim()),
      cookMin: int.tryParse(cookMin.trim()),
      totalMin: int.tryParse(totalMin.trim()),
      ingredientGroups: ingredientGroups,
      steps: [
        for (final s in steps)
          if (s.text.trim().isNotEmpty) RecipeStep(text: s.text.trim(), timerSec: s.timerSec),
      ],
      tags: [
        for (final t in tags)
          if (t.trim().isNotEmpty) t.trim(),
      ],
      cuisine: base.cuisine,
      mealType: base.mealType,
      diet: base.diet,
      nutrition: base.nutrition,
      imageUrl: base.imageUrl, // always the source's image; a picked photo goes in imagePath
      sourceUrl: base.sourceUrl,
      sourceAuthor: base.sourceAuthor,
      sourcePlatform: base.sourcePlatform,
      language: base.language,
      notes: notesText.isEmpty ? null : notesText,
      extractionMethod: base.extractionMethod,
      createdAt: base.createdAt,
      updatedAt: now,
      deletedAt: base.deletedAt,
      editedAt: now,
      imagePath: imagePath,
      dietMark: base.dietMark,
      intro: base.intro,
      favourite: base.favourite,
    );
  }

  static String _num(num? v) => v == null ? '' : (v == v.roundToDouble() ? '${v.round()}' : '$v');
}

/// Identity objects so reorderable lists keep stable keys while the text changes.
class DraftGroup {
  DraftGroup({this.name = '', List<DraftLine>? lines}) : lines = lines ?? [];
  String name;
  final List<DraftLine> lines;
}

class DraftLine {
  DraftLine(this.text, {this.original});
  String text;
  final Ingredient? original;
}

class DraftStep {
  DraftStep(this.text, {this.timerSec});
  String text;
  final int? timerSec;
}

/// Moves an item for ReorderableListView's onReorderItem (newIndex is already adjusted).
void reorder<T>(List<T> list, int oldIndex, int newIndex) => list.insert(newIndex, list.removeAt(oldIndex));
