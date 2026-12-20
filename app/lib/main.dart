import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'data/db/database.dart';
import 'providers.dart';
import 'share/share_app.dart';

Future<List<Override>> _overrides() async => [
  sharedPrefsProvider.overrideWithValue(await SharedPreferences.getInstance()),
  databaseProvider.overrideWithValue(AppDatabase()),
];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerFontLicenses();
  runApp(ProviderScope(overrides: await _overrides(), child: const SousBroApp()));
}

/// Entry point for ShareImportActivity: a bottom sheet over the app that shared the link.
@pragma('vm:entry-point')
Future<void> shareMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(ProviderScope(overrides: await _overrides(), child: const ShareApp()));
}
