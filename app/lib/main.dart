import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:image_picker_android/image_picker_android.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'data/db/database.dart';
import 'data/image_store.dart';
import 'import/background_import.dart';
import 'providers.dart';
import 'share/share_app.dart';

Future<List<Override>> _overrides(AppDatabase db, ImageStore images) async => [
  sharedPrefsProvider.overrideWithValue(await SharedPreferences.getInstance()),
  databaseProvider.overrideWithValue(db),
  imageStoreProvider.overrideWithValue(images),
];

/// Android's system photo picker: no storage/media permission needed. (Android 16+ always uses
/// it; below that the plugin defaults to ACTION_GET_CONTENT unless asked.)
void _usePhotoPicker() {
  final picker = ImagePickerPlatform.instance;
  if (Platform.isAndroid && picker is ImagePickerAndroid) picker.useAndroidPhotoPicker = true;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerFontLicenses();
  _usePhotoPicker();
  final db = AppDatabase();
  final images = await ImageStore.open();
  // Deleted recipes stay restorable for 30 days, then go for good (with their photos).
  unawaited(purgeTombstones(db, images).catchError((Object _) => 0));
  // In-app imports run under a foreground service; its "ready" notification goes once the app is open.
  final background = BackgroundImport();
  AppLifecycleListener(onResume: background.clearResult);
  runApp(
    ProviderScope(
      overrides: [...await _overrides(db, images), backgroundImportProvider.overrideWithValue(background)],
      child: const SousBroApp(),
    ),
  );
}

/// Entry point for ShareImportActivity: a bottom sheet over the app that shared the link.
@pragma('vm:entry-point')
Future<void> shareMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(ProviderScope(overrides: await _overrides(AppDatabase(), await ImageStore.open()), child: const ShareApp()));
}
