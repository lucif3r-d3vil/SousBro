import 'package:sousbro/data/recipe.dart';

/// The Recipe JSON contract (same keys as the original Python server), minus id and timestamps.
Map<String, Object?> recipeJson(Recipe r) => {
  'title': r.title,
  'description': r.description,
  'servings': r.servings,
  'prep_min': r.prepMin,
  'cook_min': r.cookMin,
  'total_min': r.totalMin,
  'ingredient_groups': [
    for (final g in r.ingredientGroups)
      {
        'name': g.name,
        'items': [
          for (final i in g.items)
            {
              'raw': i.raw,
              'quantity': i.quantity,
              'quantity_max': i.quantityMax,
              'unit': i.unit,
              'item': i.item,
              'note': i.note,
            },
        ],
      },
  ],
  'steps': [for (final s in r.steps) {'text': s.text, 'timer_sec': s.timerSec}],
  'tags': r.tags,
  'cuisine': r.cuisine,
  'meal_type': r.mealType,
  'diet': r.diet,
  'nutrition': r.nutrition == null
      ? null
      : {
          'kcal': r.nutrition!.kcal,
          'protein_g': r.nutrition!.proteinG,
          'carbs_g': r.nutrition!.carbsG,
          'fat_g': r.nutrition!.fatG,
        },
  'image_url': r.imageUrl,
  'source_url': r.sourceUrl,
  'source_author': r.sourceAuthor,
  'source_platform': r.sourcePlatform,
  'language': r.language,
  'notes': r.notes,
  'deleted_at': null,
};
