import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'askbro/ask_prefs.dart';
import 'askbro/bro_ai.dart';
import 'backup/auto_backup.dart';
import 'backup/backup_service.dart';
import 'backup/files_bridge.dart';
import 'data/db/database.dart';
import 'data/image_store.dart';
import 'data/recipe.dart';
import 'data/translation.dart';
import 'import/background_import.dart';
import 'import/import_cleanup.dart';
import 'import/import_inbox.dart';
import 'import/import_service.dart';
import 'import/llm/ai_chain.dart';
import 'import/llm/intro.dart';
import 'import/llm/translate.dart';
import 'import/ocr/ocr.dart';
import 'import/ocr/tessdata.dart';
import 'import/video/video_bridge.dart';
import 'import/video/video_engine.dart';
import 'import/video/video_importer.dart';
import 'import/web.dart';
import 'settings/ai_settings.dart';
import 'update/updater.dart';

/// Overridden in main() and in the import worker with the opened instances.
final sharedPrefsProvider = Provider<SharedPreferences>((ref) => throw UnimplementedError());
final databaseProvider = Provider<AppDatabase>((ref) => throw UnimplementedError());
final imageStoreProvider = Provider<ImageStore>((ref) => throw UnimplementedError());

final aiSettingsStoreProvider = Provider<AiSettingsStore>((ref) => AiSettingsStore(ref.watch(sharedPrefsProvider)));
final apiKeyStoreProvider = Provider<ApiKeyStore>((ref) => SecureApiKeyStore());

/// Plain HTTPS client for the AI provider check in Settings.
final settingsDioProvider = Provider<Dio>(
  (ref) => Dio(BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 20))),
);

/// The import service client (queue, cancel, progress events). Every import runs there.
final backgroundImportProvider = Provider<BackgroundImport>((ref) => BackgroundImport());

/// Results of background imports (overridden in main()).
final importInboxProvider = Provider<ImportInbox>((ref) => throw UnimplementedError());

/// The Imports screen's clear actions (never touch saved recipes).
final importsCleanerProvider = Provider<ImportsCleaner>((ref) {
  final bg = ref.watch(backgroundImportProvider);
  final bridge = ref.watch(videoBridgeProvider);
  return ImportsCleaner(
    inbox: ref.watch(importInboxProvider),
    cancel: bg.cancel,
    cancelAll: bg.cancelAll,
    discardClips: bridge.discardRetained,
    clearNotification: bg.clearResult,
  );
});

final webImporterProvider = Provider<WebImporter>((ref) => WebImporter());

final videoBridgeProvider = Provider<VideoBridge>((ref) => MethodChannelVideoBridge());
final videoEngineSettingsProvider = Provider<VideoEngineSettings>(
  (ref) => VideoEngineSettings(ref.watch(sharedPrefsProvider)),
);
final videoEngineProvider = Provider<VideoEngine>(
  (ref) => VideoEngine(ref.watch(videoBridgeProvider), ref.watch(videoEngineSettingsProvider)),
);

/// OCR language data (overridden in main() and the import worker; null in tests: no OCR).
final tessdataStoreProvider = Provider<TessdataStore?>((ref) => null);

/// The video engine (youtubedl-android) exists on Android only.
final videoImporterProvider = Provider<VideoImporter?>((ref) {
  if (!Platform.isAndroid) return null;
  final bridge = ref.watch(videoBridgeProvider);
  final tessdata = ref.watch(tessdataStoreProvider);
  return VideoImporter(
    bridge: bridge,
    engine: ref.watch(videoEngineProvider),
    ocr: tessdata == null ? null : TesseractOcr(bridge, tessdata),
  );
});

/// Runs imports on the device. The AI config (and key) is read fresh for every import.
final importServiceProvider = Provider<ImportService>(
  (ref) => ImportService(
    web: ref.watch(webImporterProvider),
    video: ref.watch(videoImporterProvider),
    loadAi: () => loadAiConfig(ref.read(aiSettingsStoreProvider), ref.read(apiKeyStoreProvider)),
    loadChain: () => loadAiChain(ref.read(aiSettingsStoreProvider), ref.read(apiKeyStoreProvider)),
  ),
);

/// Translates recipes with the importer's AI chain (retries, fallbacks, cost rules).
final recipeTranslatorProvider = Provider<RecipeTranslator>(
  (ref) =>
      RecipeTranslator(loadChain: () => loadAiChain(ref.read(aiSettingsStoreProvider), ref.read(apiKeyStoreProvider))),
);

final recipeIntroWriterProvider = Provider<RecipeIntroWriter>(
  (ref) =>
      RecipeIntroWriter(loadChain: () => loadAiChain(ref.read(aiSettingsStoreProvider), ref.read(apiKeyStoreProvider))),
);

/// Ask Bro's AI steps (ideas, then a recipe on tap), on the same chain and cost rules.
final broAiProvider = Provider<BroAi>(
  (ref) => BroAi(loadChain: () => loadAiChain(ref.read(aiSettingsStoreProvider), ref.read(apiKeyStoreProvider))),
);

/// Settings > Preferences: Ask Bro's default diet and avoid list.
final askBroPrefsProvider = Provider<AskBroPrefs>((ref) => AskBroPrefs(ref.watch(sharedPrefsProvider)));

/// The user's ingredient emojis (long-press), by normalized name.
final emojiOverridesProvider = StreamProvider<Map<String, String>>(
  (ref) => ref.watch(databaseProvider).watchEmojiOverrides(),
);

const _showEmojisKey = 'show_ingredient_emojis';

/// Settings > Appearance > "Show ingredient emojis" (default on).
class ShowEmojisController extends Notifier<bool> {
  @override
  bool build() => ref.watch(sharedPrefsProvider).getBool(_showEmojisKey) ?? true;

  Future<void> set(bool on) async {
    state = on;
    await ref.read(sharedPrefsProvider).setBool(_showEmojisKey, on);
  }
}

final showEmojisProvider = NotifierProvider<ShowEmojisController, bool>(ShowEmojisController.new);

final translationsProvider = StreamProvider.autoDispose.family<List<RecipeTranslation>, String>(
  (ref, id) => ref.watch(databaseProvider).watchTranslations(id),
);

final recipesProvider = StreamProvider.autoDispose.family<List<RecipeSummary>, String>(
  (ref, query) => ref.watch(databaseProvider).watchRecipes(query: query),
);

final recipeProvider = FutureProvider.autoDispose.family<Recipe?, String>(
  (ref, id) => ref.watch(databaseProvider).getRecipe(id),
);

/// Backups (overridden in main(): it needs app directories and the installed version).
final backupServiceProvider = Provider<BackupService?>((ref) => null);
final autoBackupSettingsProvider = Provider<AutoBackupSettings>(
  (ref) => AutoBackupSettings(ref.watch(sharedPrefsProvider)),
);
final filesBridgeProvider = Provider<FilesBridge>((ref) => const FilesBridge());

/// In-app updates from GitHub Releases (overridden in main(); null in tests: no checks).
final updaterProvider = Provider<Updater?>((ref) => null);
