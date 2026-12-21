import '../data/diet_mark.dart';
import '../data/recipe.dart';

/// Recipes newer than this are in "Recently added".
const recentWindow = Duration(days: 30);

/// "Quick" means ready in at most this many minutes (total, or prep + cook).
const quickMinutes = 30;

/// Where a recipe came from, for the source filter and the Instagram/YouTube cookbooks.
enum RecipeSource {
  website('Websites'),
  instagram('Instagram'),
  youtube('YouTube'),
  tiktok('TikTok'),
  aiCreated('AI-created'),
  manual('Added by me');

  const RecipeSource(this.label);
  final String label;
}

RecipeSource sourceOf(RecipeSummary r) {
  if (r.extractionMethod == 'ai_generated') return RecipeSource.aiCreated;
  final where = '${r.sourcePlatform ?? ''} ${Uri.tryParse(r.sourceUrl ?? '')?.host ?? ''}'.toLowerCase();
  if (where.contains('instagram')) return RecipeSource.instagram;
  if (where.contains('youtube') || where.contains('youtu.be')) return RecipeSource.youtube;
  if (where.contains('tiktok')) return RecipeSource.tiktok;
  if (r.sourceUrl != null) return RecipeSource.website;
  return RecipeSource.manual;
}

/// The recipe's veg/non-veg: the user's choice, else the guess from its ingredients.
DietMark? dietOf(RecipeSummary r) => DietMark.fromKey(r.dietMark) ?? inferDietMarkFromNames(r.ingredientNames);

/// Automatic, read-only cookbooks. Each can be hidden in the cookbook list.
enum SmartCookbook {
  favourites('Favourites', '❤️'),
  recent('Recently added', '🆕'),
  quick('Quick', '⚡'),
  veg('Veg', '🥦'),
  aiCreated('AI-created', '✨'),
  instagram('From Instagram', '📸'),
  youtube('From YouTube', '▶️');

  const SmartCookbook(this.label, this.emoji);
  final String label;
  final String emoji;

  /// The stable id used in routes and the hidden list (`smart:<name>`).
  String get id => 'smart:$name';

  static SmartCookbook? fromId(String id) => values.where((s) => s.id == id).firstOrNull;

  bool matches(RecipeSummary r, {required DateTime now}) => switch (this) {
    favourites => r.favourite,
    recent => r.createdAt != null && now.toUtc().difference(r.createdAt!.toUtc()) <= recentWindow,
    quick => r.totalMin != null && r.totalMin! > 0 && r.totalMin! <= quickMinutes,
    veg => dietOf(r) == DietMark.veg,
    aiCreated => sourceOf(r) == RecipeSource.aiCreated,
    instagram => sourceOf(r) == RecipeSource.instagram,
    youtube => sourceOf(r) == RecipeSource.youtube,
  };

  /// What it holds, in its own words (the detail screen's empty state).
  String get description => switch (this) {
    favourites => 'Tap the heart on a recipe to keep it here.',
    recent => 'Recipes you added in the last ${recentWindow.inDays} days.',
    quick => 'Recipes ready in $quickMinutes minutes or less.',
    veg => 'Vegetarian recipes (no meat, fish or eggs).',
    aiCreated => 'Recipes Ask Bro wrote for you.',
    instagram => 'Recipes imported from Instagram.',
    youtube => 'Recipes imported from YouTube.',
  };
}
