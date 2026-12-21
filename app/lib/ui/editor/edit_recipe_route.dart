import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';
import 'recipe_editor_screen.dart';

/// `/recipe/<id>/edit`: loads a saved recipe into the editor (from the detail screen, or the
/// share sheet's Review button). Discard leaves the saved recipe as it was.
class EditRecipeRoute extends ConsumerWidget {
  const EditRecipeRoute({super.key, required this.recipeId, this.openSaveTo = false});
  final String recipeId;

  /// Open the "Save to…" picker right away (the share notification's action).
  final bool openSaveTo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ref
        .watch(recipeProvider(recipeId))
        .when(
          loading: () => const Scaffold(body: Center(child: CircularProgressIndicator())),
          error: (e, _) => Scaffold(
            appBar: AppBar(),
            body: Center(child: Text("Couldn't load this recipe: $e")),
          ),
          data: (r) => r == null || r.deletedAt != null
              ? Scaffold(
                  appBar: AppBar(),
                  body: const Center(child: Text('This recipe is no longer on this device.')),
                )
              // Keyed by version so a reload after Save doesn't keep a stale draft.
              : RecipeEditorScreen(key: ValueKey(r.updatedAt), recipe: r, isNew: false, openSaveTo: openSaveTo),
        );
  }
}
