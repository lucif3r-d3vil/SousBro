import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'theme/app_theme.dart';
import 'theme/brand.dart';
import 'ui/cook/cook_mode_screen.dart';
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
            // Cook mode; `?lang=` picks the translation to cook from. Timer notifications open it.
            GoRoute(
              path: 'cook',
              builder: (_, state) =>
                  CookModeScreen(recipeId: state.pathParameters['id']!, lang: state.uri.queryParameters['lang']),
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

class SousBroApp extends ConsumerWidget {
  const SousBroApp({super.key, this.routerConfig});

  /// Tests pass their own router; the app uses [router].
  final RouterConfig<Object>? routerConfig;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(appThemeProvider);
    return MaterialApp.router(
      title: 'SousBro',
      debugShowCheckedModeBanner: false,
      theme: BrandTheme.light,
      darkTheme: mode.darkTheme,
      themeMode: mode.themeMode,
      routerConfig: routerConfig ?? router,
      // The navigation bar follows the theme in use (System resolves to light or dark here).
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: navigationBarStyle(Theme.of(context)),
        child: child ?? const SizedBox.shrink(),
      ),
    );
  }
}

/// Bundled fonts are OFL: their licenses must ship with the app (shown on the licenses page).
void registerFontLicenses() {
  LicenseRegistry.addLicense(() async* {
    for (final (name, file) in [('Inter', 'OFL-Inter.txt'), ('Bricolage Grotesque', 'OFL-BricolageGrotesque.txt')]) {
      yield LicenseEntryWithLineBreaks([name], await rootBundle.loadString('assets/fonts/$file'));
    }
  });
}
