import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'data/db/database.dart';
import 'data/recipe.dart';
import 'import/import_service.dart';
import 'import/web.dart';
import 'settings/ai_settings.dart';

/// Overridden in main() / shareMain() with the opened instances.
final sharedPrefsProvider = Provider<SharedPreferences>((ref) => throw UnimplementedError());
final databaseProvider = Provider<AppDatabase>((ref) => throw UnimplementedError());

final aiSettingsStoreProvider = Provider<AiSettingsStore>((ref) => AiSettingsStore(ref.watch(sharedPrefsProvider)));
final apiKeyStoreProvider = Provider<ApiKeyStore>((ref) => SecureApiKeyStore());

/// Plain HTTPS client for the AI provider check in Settings.
final settingsDioProvider = Provider<Dio>(
  (ref) => Dio(BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 20))),
);

final webImporterProvider = Provider<WebImporter>((ref) => WebImporter());

/// Runs imports on the device. The AI config (and key) is read fresh for every import.
final importServiceProvider = Provider<ImportService>(
  (ref) => ImportService(
    web: ref.watch(webImporterProvider),
    loadAi: () => loadAiConfig(ref.read(aiSettingsStoreProvider), ref.read(apiKeyStoreProvider)),
  ),
);

final recipesProvider = StreamProvider.autoDispose.family<List<RecipeSummary>, String>(
  (ref, query) => ref.watch(databaseProvider).watchRecipes(query: query),
);

final recipeProvider = FutureProvider.autoDispose.family<Recipe?, String>(
  (ref, id) => ref.watch(databaseProvider).getRecipe(id),
);
