import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'data/recipe.dart';
import 'theme/brand.dart';
import 'ui/editor/edit_recipe_route.dart';
import 'ui/editor/recipe_editor_screen.dart';
import 'ui/recipe_detail_screen.dart';
import 'ui/recipes_list_screen.dart';
import 'ui/settings_screen.dart';

/// `sousbro://open/recipe/<id>` arrives here as `/recipe/<id>` (see AndroidManifest), and the
/// share sheet's Review button as `/recipe/<id>/edit`.
final router = GoRouter(
  routes: [
    GoRoute(
      path: '/',
      builder: (_, _) => const RecipesListScreen(),
      routes: [
        GoRoute(
          path: 'recipe/:id',
          builder: (_, state) => RecipeDetailScreen(recipeId: state.pathParameters['id']!),
          routes: [
            GoRoute(
              path: 'edit',
              builder: (_, state) => EditRecipeRoute(recipeId: state.pathParameters['id']!),
            ),
          ],
        ),
        // A fresh in-app import, not saved yet: review it, then Save or Discard.
        GoRoute(
          path: 'review',
          redirect: (_, state) => state.extra is Recipe ? null : '/',
          builder: (_, state) => RecipeEditorScreen(
            recipe: state.extra! as Recipe,
            isNew: true,
            onSaved: (context, saved) => context.pushReplacement('/recipe/${saved.id}'),
          ),
        ),
        GoRoute(path: 'settings', builder: (_, _) => const SettingsScreen()),
      ],
    ),
  ],
);

class SousBroApp extends StatelessWidget {
  const SousBroApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp.router(
    title: 'SousBro',
    debugShowCheckedModeBanner: false,
    theme: BrandTheme.light,
    darkTheme: BrandTheme.dark,
    routerConfig: router,
  );
}

/// Bundled fonts are OFL: their licenses must ship with the app (shown on the licenses page).
void registerFontLicenses() {
  LicenseRegistry.addLicense(() async* {
    for (final (name, file) in [('Inter', 'OFL-Inter.txt'), ('Bricolage Grotesque', 'OFL-BricolageGrotesque.txt')]) {
      yield LicenseEntryWithLineBreaks([name], await rootBundle.loadString('assets/fonts/$file'));
    }
  });
}
