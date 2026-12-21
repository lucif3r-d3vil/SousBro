import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'theme/app_theme.dart';
import 'theme/brand.dart';
import 'ui/askbro/ask_bro_screen.dart';
import 'ui/askbro/what_can_i_cook_screen.dart';
import 'ui/cook/cook_mode_screen.dart';
import 'ui/discover/discover_screen.dart';
import 'ui/cookbooks/cookbook_detail_screen.dart';
import 'ui/cookbooks/cookbooks_screen.dart';
import 'ui/cookbooks/open_cookbook_screen.dart';
import 'ui/grocery/grocery_screen.dart';
import 'ui/home_shell.dart';
import 'ui/plan/plan_screen.dart';
import 'ui/editor/edit_recipe_route.dart';
import 'ui/import_result_screen.dart';
import 'ui/recipe_detail_screen.dart';
import 'ui/recipes_list_screen.dart';
import 'ui/imports_screen.dart';
import 'ui/settings_backup.dart';
import 'ui/settings_diagnostics.dart';
import 'ui/settings_preferences.dart';
import 'ui/settings_screen.dart';
import 'ui/settings_updates.dart';
import 'update/releases.dart';

final _rootKey = GlobalKey<NavigatorState>();

/// `sousbro://open/<path>` links arrive here as `/<path>` (see AndroidManifest). Import
/// notifications open `/import/<id>`. Recipes, Plan and Groceries are tabs; every other screen
/// opens over the tabs (root navigator) and goes back to the tab it came from.
final router = GoRouter(
  navigatorKey: _rootKey,
  routes: [
    // Discover (from Ask Bro or the home screen): searches only once it opens.
    GoRoute(path: '/discover', builder: (_, _) => const DiscoverScreen()),
    StatefulShellRoute.indexedStack(
      builder: (_, _, shell) => HomeShell(shell: shell),
      branches: [
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const RecipesListScreen(),
              routes: [
                GoRoute(
                  parentNavigatorKey: _rootKey,
                  path: 'recipe/:id',
                  builder: (_, state) => RecipeDetailScreen(recipeId: state.pathParameters['id']!),
                  routes: [
                    GoRoute(
                      parentNavigatorKey: _rootKey,
                      path: 'edit',
                      // `?saveTo=1`: the "Save to…" notification action opens the cookbook picker.
                      builder: (_, state) => EditRecipeRoute(
                        recipeId: state.pathParameters['id']!,
                        openSaveTo: state.uri.queryParameters['saveTo'] == '1',
                      ),
                    ),
                    // Cook mode; `?lang=` picks the translation to cook from. Timer notifications open it.
                    GoRoute(
                      parentNavigatorKey: _rootKey,
                      path: 'cook',
                      builder: (_, state) => CookModeScreen(
                        recipeId: state.pathParameters['id']!,
                        lang: state.uri.queryParameters['lang'],
                      ),
                    ),
                  ],
                ),
                // A finished background import (shared or pasted): review editor or error.
                GoRoute(
                  parentNavigatorKey: _rootKey,
                  path: 'import/:id',
                  builder: (_, state) => ImportResultScreen(
                    importId: state.pathParameters['id']!,
                    openSaveTo: state.uri.queryParameters['saveTo'] == '1',
                  ),
                ),
                GoRoute(parentNavigatorKey: _rootKey, path: 'cookbooks', builder: (_, _) => const CookbooksScreen()),
                GoRoute(
                  parentNavigatorKey: _rootKey,
                  path: 'cookbook/:id',
                  builder: (_, state) => CookbookDetailScreen(cookbookId: state.pathParameters['id']!),
                ),
                // A .sousbro file opened from another app (MainActivity hands over a token).
                GoRoute(
                  parentNavigatorKey: _rootKey,
                  path: 'open-file',
                  builder: (_, state) => OpenCookbookScreen(token: state.uri.queryParameters['token'] ?? ''),
                ),
                GoRoute(parentNavigatorKey: _rootKey, path: 'imports', builder: (_, _) => const ImportsScreen()),
                GoRoute(
                  parentNavigatorKey: _rootKey,
                  path: 'settings',
                  builder: (_, _) => const SettingsScreen(),
                  routes: [
                    GoRoute(parentNavigatorKey: _rootKey, path: 'backup', builder: (_, _) => const BackupScreen()),
                    GoRoute(
                      parentNavigatorKey: _rootKey,
                      path: 'diagnostics',
                      builder: (_, _) => const DiagnosticsScreen(),
                    ),
                    GoRoute(
                      parentNavigatorKey: _rootKey,
                      path: 'preferences',
                      builder: (_, _) => const PreferencesScreen(),
                    ),
                    GoRoute(
                      parentNavigatorKey: _rootKey,
                      path: 'updates',
                      builder: (_, state) => UpdatesScreen(release: state.extra as Release?),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [GoRoute(path: '/plan', builder: (_, _) => const PlanScreen())],
        ),
        StatefulShellBranch(
          routes: [GoRoute(path: '/groceries', builder: (_, _) => const GroceryScreen())],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/ask',
              builder: (_, _) => const AskBroScreen(),
              routes: [GoRoute(path: 'cook', builder: (_, _) => const WhatCanICookScreen())],
            ),
          ],
        ),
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
    final accent = ref.watch(accentProvider);
    // Wallpaper colours (Material You) come from Android 12+; elsewhere they're null (Tomato).
    return DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) => MaterialApp.router(
        title: 'SousBro',
        debugShowCheckedModeBanner: false,
        theme: BrandTheme.build(Brightness.light, accent: accent, wallpaper: lightDynamic?.primary),
        darkTheme: mode.darkThemeWith(accent, wallpaper: darkDynamic?.primary),
        themeMode: mode.themeMode,
        routerConfig: routerConfig ?? router,
        // The navigation bar follows the theme in use (System resolves to light or dark here).
        builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
          value: navigationBarStyle(Theme.of(context)),
          child: child ?? const SizedBox.shrink(),
        ),
      ),
    );
  }
}

/// Nutrition estimates use a table built from USDA FoodData Central (assets/nutrition).
const usdaCredit =
    'Nutrition estimates use data from USDA FoodData Central: Foundation Foods, SR Legacy and '
    'FNDDS. U.S. Department of Agriculture, Agricultural Research Service. FoodData Central, '
    'fdc.nal.usda.gov. Public domain (CC0 1.0). SousBro selected and converted the values; '
    'USDA does not endorse SousBro.';

/// Bundled fonts are OFL: their licenses must ship with the app (shown on the licenses page).
void registerFontLicenses() {
  LicenseRegistry.addLicense(() async* {
    for (final (name, file) in [('Inter', 'OFL-Inter.txt'), ('Bricolage Grotesque', 'OFL-BricolageGrotesque.txt')]) {
      yield LicenseEntryWithLineBreaks([name], await rootBundle.loadString('assets/fonts/$file'));
    }
    yield const LicenseEntryWithLineBreaks(['USDA FoodData Central'], usdaCredit);
  });
}
