import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import 'backup_format.dart';
import 'backup_service.dart';
import 'files_bridge.dart';

enum BackupFrequency {
  daily(1, 'Daily'),
  weekly(7, 'Weekly');

  const BackupFrequency(this.days, this.label);
  final int days;
  final String label;
}

/// A backup older than this (or none at all) gets a warning in Settings.
const staleBackupAge = Duration(days: 14);

bool backupIsStale(DateTime? last, DateTime now) => last == null || now.difference(last) > staleBackupAge;

final _autoName = RegExp(r'^SousBro-backup-\d{4}-\d{2}-\d{2}\.sousbro$');

/// The automatic backups beyond the newest [keep] (names sort by date). Other files are never
/// touched, so a folder shared with other things is safe.
List<String> backupsToDelete(Iterable<String> names, int keep) {
  final ours = names.where(_autoName.hasMatch).toList()..sort((a, b) => b.compareTo(a));
  return ours.skip(keep).toList();
}

/// Automatic backup settings (off by default). The folder is a persisted SAF tree permission,
/// so it's never part of a backup itself.
class AutoBackupSettings {
  AutoBackupSettings(this._prefs);
  final SharedPreferences _prefs;

  static const _enabledKey = 'backup_auto_enabled';
  static const _frequencyKey = 'backup_auto_frequency';
  static const _keepKey = 'backup_auto_keep';
  static const _folderUriKey = 'backup_auto_folder_uri';
  static const _folderNameKey = 'backup_auto_folder_name';
  static const _errorKey = 'backup_last_error';
  static const defaultKeep = 5;

  Future<void> reload() => _prefs.reload();

  bool get enabled => _prefs.getBool(_enabledKey) ?? false;
  BackupFrequency get frequency => BackupFrequency.values.firstWhere(
    (f) => f.name == _prefs.getString(_frequencyKey),
    orElse: () => BackupFrequency.weekly,
  );
  int get keep => _prefs.getInt(_keepKey) ?? defaultKeep;
  String? get folderUri => _prefs.getString(_folderUriKey);
  String? get folderName => _prefs.getString(_folderNameKey);
  String? get lastError => _prefs.getString(_errorKey);

  Future<void> setEnabled(bool on) => _prefs.setBool(_enabledKey, on);
  Future<void> setFrequency(BackupFrequency f) => _prefs.setString(_frequencyKey, f.name);
  Future<void> setKeep(int n) => _prefs.setInt(_keepKey, n.clamp(1, 50));
  Future<void> setFolder(String uri, String name) async {
    await _prefs.setString(_folderUriKey, uri);
    await _prefs.setString(_folderNameKey, name);
  }

  Future<void> setLastError(String? e) => e == null ? _prefs.remove(_errorKey) : _prefs.setString(_errorKey, e);
}

/// One automatic backup: export to the cache, copy into the chosen folder, drop old ones.
/// Returns false (and records why) when it fails.
Future<bool> runAutoBackup({
  required BackupService service,
  required AutoBackupSettings settings,
  required FilesBridge files,
  required Directory cacheDir,
  DateTime? now,
}) async {
  await settings.reload();
  final folder = settings.folderUri;
  if (!settings.enabled || folder == null) return true;
  final name = backupFileName(now ?? DateTime.now());
  final tmp = File('${cacheDir.path}/auto-backup/$name');
  try {
    await service.exportTo(tmp, record: false);
    await files.writeToFolder(folder, name, tmp.path);
    for (final old in backupsToDelete(await files.listFolder(folder), settings.keep)) {
      await files.deleteFromFolder(folder, old);
    }
    await service.recordBackup();
    await settings.setLastError(null);
    return true;
  } catch (e) {
    await settings.setLastError(
      e is BackupException ? e.message : "Couldn't write to the backup folder. Pick it again in Settings.",
    );
    return false;
  } finally {
    if (await tmp.exists()) await tmp.delete();
  }
}
