import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'data/db/database.dart';
import 'data/image_store.dart';
import 'data/recipe.dart';
import 'import/background_import.dart';
import 'import/import_service.dart';
import 'import/video/video_bridge.dart';
import 'import/video/video_engine.dart';
import 'import/video/video_importer.dart';
import 'import/web.dart';
import 'settings/ai_settings.dart';

/// Overridden in main() / shareMain() with the opened instances.
final sharedPrefsProvider = Provider<SharedPreferences>((ref) => throw UnimplementedError());
final databaseProvider = Provider<AppDatabase>((ref) => throw UnimplementedError());
final imageStoreProvider = Provider<ImageStore>((ref) => throw UnimplementedError());

final aiSettingsStoreProvider = Provider<AiSettingsStore>((ref) => AiSettingsStore(ref.watch(sharedPrefsProvider)));
final apiKeyStoreProvider = Provider<ApiKeyStore>((ref) => SecureApiKeyStore());

/// Plain HTTPS client for the AI provider check in Settings.
final settingsDioProvider = Provider<Dio>(
  (ref) => Dio(BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 20))),
);

/// The app's foreground-service hook for in-app imports (null in the share sheet and in tests).
final backgroundImportProvider = Provider<BackgroundImport?>((ref) => null);

final webImporterProvider = Provider<WebImporter>((ref) => WebImporter());

final videoBridgeProvider = Provider<VideoBridge>((ref) => MethodChannelVideoBridge());
final videoEngineSettingsProvider = Provider<VideoEngineSettings>(
  (ref) => VideoEngineSettings(ref.watch(sharedPrefsProvider)),
);
final videoEngineProvider = Provider<VideoEngine>(
  (ref) => VideoEngine(ref.watch(videoBridgeProvider), ref.watch(videoEngineSettingsProvider)),
);

/// The video engine (youtubedl-android) exists on Android only.
final videoImporterProvider = Provider<VideoImporter?>(
  (ref) => Platform.isAndroid
      ? VideoImporter(bridge: ref.watch(videoBridgeProvider), engine: ref.watch(videoEngineProvider))
      : null,
);

/// Runs imports on the device. The AI config (and key) is read fresh for every import.
final importServiceProvider = Provider<ImportService>(
  (ref) => ImportService(
    web: ref.watch(webImporterProvider),
    video: ref.watch(videoImporterProvider),
    loadAi: () => loadAiConfig(ref.read(aiSettingsStoreProvider), ref.read(apiKeyStoreProvider)),
  ),
);

final recipesProvider = StreamProvider.autoDispose.family<List<RecipeSummary>, String>(
  (ref, query) => ref.watch(databaseProvider).watchRecipes(query: query),
);

final recipeProvider = FutureProvider.autoDispose.family<Recipe?, String>(
  (ref, id) => ref.watch(databaseProvider).getRecipe(id),
);
