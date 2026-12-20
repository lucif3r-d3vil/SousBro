import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'data/db/database.dart';
import 'data/recipe.dart';
import 'import/import_client.dart';
import 'settings/ai_settings.dart';

/// Overridden in main() / shareMain() with the opened instances.
final sharedPrefsProvider = Provider<SharedPreferences>((ref) => throw UnimplementedError());
final databaseProvider = Provider<AppDatabase>((ref) => throw UnimplementedError());

const defaultServerUrl = 'http://localhost:8000';
const _serverUrlKey = 'server_url';

class ServerUrlNotifier extends Notifier<String> {
  @override
  String build() => ref.watch(sharedPrefsProvider).getString(_serverUrlKey) ?? defaultServerUrl;

  Future<void> set(String url) async {
    final clean = url.trim().replaceAll(RegExp(r'/+$'), '');
    await ref.read(sharedPrefsProvider).setString(_serverUrlKey, clean);
    state = clean;
  }
}

final serverUrlProvider = NotifierProvider<ServerUrlNotifier, String>(ServerUrlNotifier.new);

Dio buildDio(String baseUrl) => Dio(
  BaseOptions(
    baseUrl: baseUrl,
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 30),
    contentType: Headers.jsonContentType,
  ),
);

final importClientProvider = Provider<ImportClient>((ref) => ImportClient(buildDio(ref.watch(serverUrlProvider))));

final aiSettingsStoreProvider = Provider<AiSettingsStore>((ref) => AiSettingsStore(ref.watch(sharedPrefsProvider)));
final apiKeyStoreProvider = Provider<ApiKeyStore>((ref) => SecureApiKeyStore());

/// Plain HTTPS client for the AI provider check in Settings.
final settingsDioProvider = Provider<Dio>(
  (ref) => Dio(BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 20))),
);

final recipesProvider = StreamProvider.autoDispose.family<List<RecipeSummary>, String>(
  (ref, query) => ref.watch(databaseProvider).watchRecipes(query: query),
);

final recipeProvider = FutureProvider.autoDispose.family<Recipe?, String>(
  (ref, id) => ref.watch(databaseProvider).getRecipe(id),
);
