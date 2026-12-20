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
import 'import/import_inbox.dart';
import 'import/ocr/tessdata.dart';
import 'import/video/video_bridge.dart';
import 'import/worker/import_worker.dart';
import 'providers.dart';
import 'theme/app_theme.dart';

Future<List<Override>> _overrides(AppDatabase db, ImageStore images, SharedPreferences prefs) async => [
  sharedPrefsProvider.overrideWithValue(prefs),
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
  final inbox = await ImportInbox.open();
  // Deleted recipes stay restorable for 30 days, then go for good (with their photos).
  unawaited(purgeTombstones(db, images).catchError((Object _) => 0));
  unawaited(inbox.purge().catchError((Object _) => 0)); // unopened import results: 7 days
  // Imports run in the worker engine, which writes the DB too: refresh the lists when one ends.
  final background = BackgroundImport();
  background.events.where((e) => e.isFinal).listen((_) => db.markTablesUpdated({db.recipes}));
  AppLifecycleListener(onResume: () => db.markTablesUpdated({db.recipes}));
  final prefs = await SharedPreferences.getInstance();
  unawaited(syncThemeToPlatform(prefs));
  runApp(
    ProviderScope(
      overrides: [
        ...await _overrides(db, images, prefs),
        backgroundImportProvider.overrideWithValue(background),
        importInboxProvider.overrideWithValue(inbox),
        tessdataStoreProvider.overrideWithValue(await TessdataStore.open(sha256: MethodChannelVideoBridge().sha256)),
      ],
      child: const SousBroApp(),
    ),
  );
}

/// Entry point of the headless import engine started by ImportForegroundService.kt.
@pragma('vm:entry-point')
Future<void> importWorkerMain() => runImportWorker();
