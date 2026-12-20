import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'theme/brand.dart';
import 'ui/editor/edit_recipe_route.dart';
import 'ui/import_result_screen.dart';
import 'ui/recipe_detail_screen.dart';
import 'ui/recipes_list_screen.dart';
import 'ui/imports_screen.dart';
import 'ui/settings_screen.dart';

/// `sousbro://open/<path>` links arrive here as `/<path>` (see AndroidManifest). Import
/// notifications open `/import/<id>`.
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
        // A finished background import (shared or pasted): review editor or error.
        GoRoute(
          path: 'import/:id',
          builder: (_, state) => ImportResultScreen(importId: state.pathParameters['id']!),
        ),
        GoRoute(path: 'imports', builder: (_, _) => const ImportsScreen()),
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
