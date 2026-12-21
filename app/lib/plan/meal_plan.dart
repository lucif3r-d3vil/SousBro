enum MealSlot {
  breakfast('Breakfast'),
  lunch('Lunch'),
  dinner('Dinner'),
  snack('Snack');

  const MealSlot(this.label);
  final String label;

  static MealSlot parse(String name) => values.firstWhere((s) => s.name == name, orElse: () => MealSlot.dinner);
}

/// One planned meal: a recipe, or free text ("Leftovers", "Eat out"). Local-only.
class PlanEntry {
  const PlanEntry({
    required this.id,
    required this.day,
    required this.slot,
    required this.position,
    this.recipeId,
    this.recipeTitle,
    this.recipeServings,
    this.note,
    this.servings,
  });

  final String id;

  /// `yyyy-MM-dd`.
  final String day;
  final MealSlot slot;
  final int position;
  final String? recipeId;
  final String? recipeTitle;

  /// The recipe's own servings (null when it has none).
  final double? recipeServings;

  /// Free-text entries only.
  final String? note;

  /// Servings for this meal. For a recipe without servings this is a multiplier (1 = as written).
  final double? servings;

  bool get isRecipe => recipeId != null;
  String get title => recipeTitle ?? note ?? '';

  /// How much to scale the recipe's amounts for this entry.
  double get factor => entryFactor(recipeServings: recipeServings, servings: servings);
}

/// The scale factor for an entry: its servings over the recipe's, or a plain multiplier when
/// the recipe has no servings. Missing or invalid values mean 1×.
double entryFactor({double? recipeServings, double? servings}) {
  if (servings == null || servings <= 0) return 1;
  if (recipeServings == null || recipeServings <= 0) return servings;
  return servings / recipeServings;
}
