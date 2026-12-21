import 'package:uuid/uuid.dart';

import 'recipe_intro.dart';

export 'recipe_intro.dart';

/// The Recipe JSON contract: import, export and backup format (see CLAUDE.md "Core data model").
/// `extractionMethod` is not part of the Recipe JSON: it comes from the import result.
class Recipe {
  const Recipe({
    required this.id,
    required this.title,
    this.description,
    this.servings,
    this.prepMin,
    this.cookMin,
    this.totalMin,
    this.ingredientGroups = const [],
    this.steps = const [],
    this.tags = const [],
    this.cuisine,
    this.mealType,
    this.diet = const [],
    this.nutrition,
    this.imageUrl,
    this.sourceUrl,
    this.sourceAuthor,
    this.sourcePlatform,
    this.language,
    this.notes,
    this.extractionMethod,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.editedAt,
    this.imagePath,
    this.dietMark,
    this.intro,
    this.favourite = false,
  });

  final String id;
  final String title;
  final String? description;
  final double? servings;
  final int? prepMin;
  final int? cookMin;
  final int? totalMin;
  final List<IngredientGroup> ingredientGroups;
  final List<RecipeStep> steps;
  final List<String> tags;
  final String? cuisine;
  final String? mealType;
  final List<String> diet;
  final Nutrition? nutrition;
  final String? imageUrl;
  final String? sourceUrl;
  final String? sourceAuthor;
  final String? sourcePlatform;
  final String? language;
  final String? notes;
  final String? extractionMethod; // schema | llm | video | ai_generated (Ask Bro) | null (manual)
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;

  /// App-only (not in the Recipe JSON): when the user last saved it from the editor.
  final DateTime? editedAt;

  /// App-only (not in the Recipe JSON): file name of a picked photo in the app's image folder.
  /// Shown instead of [imageUrl], which always stays the source's image.
  final String? imagePath;

  /// App-only: the user's veg/non-veg choice ([dietMarkVeg] or [dietMarkNonVeg]); null means
  /// inferred from the ingredients (see `lib/data/diet_mark.dart`).
  final String? dietMark;

  /// App-only: "About this dish", AI-written.
  final RecipeIntro? intro;

  /// App-only: the user's heart (the Favourites cookbook).
  final bool favourite;

  /// llm / video imports are best-effort: the app asks the user to check them until they've
  /// reviewed (saved from the editor) once. An AI-created recipe ([isAiGenerated]) keeps its
  /// "not tested" banner until the user edits and saves it after it was first saved.
  bool get needsCheck =>
      editedAt == null && (extractionMethod == 'llm' || extractionMethod == 'video' || isAiGenerated);

  /// Written by Ask Bro, not imported: the one kind of recipe with no `source_url`.
  bool get isAiGenerated => extractionMethod == 'ai_generated';

  Recipe copyWith({
    String? id,
    String? title,
    List<IngredientGroup>? ingredientGroups,
    List<RecipeStep>? steps,
    List<String>? tags,
    DateTime? createdAt,
    DateTime? updatedAt,
    Object? editedAt = _keep,
    Object? imagePath = _keep,
    Object? dietMark = _keep,
    Object? intro = _keep,
    Object? deletedAt = _keep,
    Object? description = _keep,
    Object? notes = _keep,
    Object? language = _keep,
    bool? favourite,
  }) => Recipe(
    id: id ?? this.id,
    title: title ?? this.title,
    description: description == _keep ? this.description : description as String?,
    servings: servings,
    prepMin: prepMin,
    cookMin: cookMin,
    totalMin: totalMin,
    ingredientGroups: ingredientGroups ?? this.ingredientGroups,
    steps: steps ?? this.steps,
    tags: tags ?? this.tags,
    cuisine: cuisine,
    mealType: mealType,
    diet: diet,
    nutrition: nutrition,
    imageUrl: imageUrl,
    sourceUrl: sourceUrl,
    sourceAuthor: sourceAuthor,
    sourcePlatform: sourcePlatform,
    language: language == _keep ? this.language : language as String?,
    notes: notes == _keep ? this.notes : notes as String?,
    extractionMethod: extractionMethod,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt == _keep ? this.deletedAt : deletedAt as DateTime?,
    editedAt: editedAt == _keep ? this.editedAt : editedAt as DateTime?,
    imagePath: imagePath == _keep ? this.imagePath : imagePath as String?,
    dietMark: dietMark == _keep ? this.dietMark : dietMark as String?,
    intro: intro == _keep ? this.intro : intro as RecipeIntro?,
    favourite: favourite ?? this.favourite,
  );

  static const _keep = Object();

  /// The Recipe JSON (schema.org-style keys). App-only fields (extraction method, edited_at,
  /// image_path) are left out, as in exports.
  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'description': description,
    'servings': servings,
    'prep_min': prepMin,
    'cook_min': cookMin,
    'total_min': totalMin,
    'ingredient_groups': [for (final g in ingredientGroups) g.toJson()],
    'steps': [for (final s in steps) s.toJson()],
    'tags': tags,
    'cuisine': cuisine,
    'meal_type': mealType,
    'diet': diet,
    'nutrition': nutrition?.toJson(),
    'image_url': imageUrl,
    'source_url': sourceUrl,
    'source_author': sourceAuthor,
    'source_platform': sourcePlatform,
    'language': language,
    'notes': notes,
    'created_at': createdAt.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
    'deleted_at': deletedAt?.toUtc().toIso8601String(),
  };

  factory Recipe.fromJson(Map<String, dynamic> j, {String? extractionMethod}) {
    final now = DateTime.now().toUtc();
    return Recipe(
      id: j['id'] as String? ?? const Uuid().v4(),
      title: j['title'] as String,
      description: j['description'] as String?,
      servings: (j['servings'] as num?)?.toDouble(),
      prepMin: j['prep_min'] as int?,
      cookMin: j['cook_min'] as int?,
      totalMin: j['total_min'] as int?,
      ingredientGroups: [
        for (final g in j['ingredient_groups'] as List? ?? const [])
          IngredientGroup.fromJson(g as Map<String, dynamic>),
      ],
      steps: [for (final s in j['steps'] as List? ?? const []) RecipeStep.fromJson(s as Map<String, dynamic>)],
      tags: [for (final t in j['tags'] as List? ?? const []) t as String],
      cuisine: j['cuisine'] as String?,
      mealType: j['meal_type'] as String?,
      diet: [for (final d in j['diet'] as List? ?? const []) d as String],
      nutrition: j['nutrition'] == null ? null : Nutrition.fromJson(j['nutrition'] as Map<String, dynamic>),
      imageUrl: j['image_url'] as String?,
      sourceUrl: j['source_url'] as String?,
      sourceAuthor: j['source_author'] as String?,
      sourcePlatform: j['source_platform'] as String?,
      language: j['language'] as String?,
      notes: j['notes'] as String?,
      extractionMethod: extractionMethod,
      createdAt: _date(j['created_at']) ?? now,
      updatedAt: _date(j['updated_at']) ?? now,
      deletedAt: _date(j['deleted_at']),
    );
  }

  static DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v)?.toUtc() : null;
}

class IngredientGroup {
  const IngredientGroup({this.name, required this.items});
  final String? name;
  final List<Ingredient> items;

  Map<String, Object?> toJson() => {
    'name': name,
    'items': [for (final i in items) i.toJson()],
  };

  factory IngredientGroup.fromJson(Map<String, dynamic> j) => IngredientGroup(
    name: j['name'] as String?,
    items: [for (final i in j['items'] as List) Ingredient.fromJson(i as Map<String, dynamic>)],
  );
}

class Ingredient {
  const Ingredient({required this.raw, this.quantity, this.quantityMax, this.unit, required this.item, this.note});
  final String raw;
  final double? quantity;
  final double? quantityMax;
  final String? unit;
  final String item;
  final String? note;

  Map<String, Object?> toJson() => {
    'raw': raw,
    'quantity': quantity,
    'quantity_max': quantityMax,
    'unit': unit,
    'item': item,
    'note': note,
  };

  factory Ingredient.fromJson(Map<String, dynamic> j) => Ingredient(
    raw: j['raw'] as String,
    quantity: (j['quantity'] as num?)?.toDouble(),
    quantityMax: (j['quantity_max'] as num?)?.toDouble(),
    unit: j['unit'] as String?,
    item: j['item'] as String? ?? j['raw'] as String,
    note: j['note'] as String?,
  );
}

class RecipeStep {
  const RecipeStep({required this.text, this.timerSec});
  final String text;
  final int? timerSec;

  Map<String, Object?> toJson() => {'text': text, 'timer_sec': timerSec};

  factory RecipeStep.fromJson(Map<String, dynamic> j) =>
      RecipeStep(text: j['text'] as String, timerSec: j['timer_sec'] as int?);
}

class Nutrition {
  const Nutrition({this.kcal, this.proteinG, this.carbsG, this.fatG});
  final double? kcal;
  final double? proteinG;
  final double? carbsG;
  final double? fatG;

  Map<String, Object?> toJson() => {'kcal': kcal, 'protein_g': proteinG, 'carbs_g': carbsG, 'fat_g': fatG};

  factory Nutrition.fromJson(Map<String, dynamic> j) => Nutrition(
    kcal: (j['kcal'] as num?)?.toDouble(),
    proteinG: (j['protein_g'] as num?)?.toDouble(),
    carbsG: (j['carbs_g'] as num?)?.toDouble(),
    fatG: (j['fat_g'] as num?)?.toDouble(),
  );
}

/// What the recipes list needs: no joins.
class RecipeSummary {
  const RecipeSummary({
    required this.id,
    required this.title,
    this.imageUrl,
    this.imagePath,
    this.sourceAuthor,
    this.sourcePlatform,
    this.sourceUrl,
    this.servings,
    this.totalMin,
    this.cuisine,
    this.dietMark,
    this.ingredientNames = const [],
    this.extractionMethod,
    this.favourite = false,
    this.createdAt,
    this.addedAt,
  });
  final String id;
  final String title;
  final String? imageUrl;
  final String? imagePath;
  final String? sourceAuthor;
  final String? sourcePlatform;
  final String? sourceUrl;
  final double? servings;

  /// Total time, or prep + cook when there's no total.
  final int? totalMin;
  final String? cuisine;

  /// The user's veg/non-veg choice (app-only); null: inferred from [ingredientNames].
  final String? dietMark;

  /// Ingredient items, in order (for the veg/non-veg guess and the placeholder emoji).
  final List<String> ingredientNames;

  final String? extractionMethod;
  final bool favourite;
  final DateTime? createdAt;

  /// When it was added to the cookbook being shown (null outside a cookbook).
  final DateTime? addedAt;
}
