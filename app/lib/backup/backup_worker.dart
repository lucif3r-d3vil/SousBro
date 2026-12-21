import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/db/database.dart';
import '../data/image_store.dart';
import 'auto_backup.dart';
import 'backup_service.dart';
import 'files_bridge.dart';

/// The automatic backup, in the headless engine BackupWorker.kt starts. Says "done" either way.
Future<void> runBackupWorker() async {
  WidgetsFlutterBinding.ensureInitialized();
  const done = MethodChannel('sousbro/backup_worker');
  var ok = false;
  AppDatabase? db;
  try {
    db = AppDatabase();
    final prefs = await SharedPreferences.getInstance();
    final info = await const MethodChannel('sousbro/app').invokeMapMethod<String, Object?>('info');
    final service = BackupService(
      db: db,
      prefs: prefs,
      imageDir: (await ImageStore.open()).dir,
      safetyDir: Directory('${(await getApplicationDocumentsDirectory()).path}/backups'),
      appVersion: info?['version'] as String? ?? '?',
    );
    ok = await runAutoBackup(
      service: service,
      settings: AutoBackupSettings(prefs),
      files: const FilesBridge(),
      cacheDir: await getTemporaryDirectory(),
    );
  } catch (_) {
    ok = false;
  } finally {
    await db?.close();
    await done.invokeMethod('done', ok);
  }
}
