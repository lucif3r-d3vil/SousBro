import 'package:uuid/uuid.dart';

import 'db/database.dart';
import 'image_store.dart';
import 'recipe.dart';

/// Saves a copy with a new id and its own copy of the photo. Source and attribution stay, and
/// a reviewed recipe stays reviewed.
Future<Recipe> duplicateRecipe(AppDatabase db, ImageStore images, Recipe r, {DateTime? now}) async {
  final at = (now ?? DateTime.now()).toUtc();
  final copy = r.copyWith(
    id: const Uuid().v4(),
    title: '${r.title} (copy)',
    createdAt: at,
    updatedAt: at,
    deletedAt: null,
    favourite: false,
    imagePath: r.imagePath == null ? null : await images.copy(r.imagePath!),
  );
  await db.saveRecipe(copy);
  return copy;
}
