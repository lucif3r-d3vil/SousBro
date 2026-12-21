import 'package:flutter/services.dart';

/// Android's file picker (Storage Access Framework) and share sheet for backup files, plus the
/// automatic-backup schedule. Kotlin side: FilesBridge.kt. No plugin needed.
class FilesBridge {
  const FilesBridge([this._ch = const MethodChannel('sousbro/files')]);
  final MethodChannel _ch;

  /// Lets the user save [path] as [name] anywhere (Downloads, Drive...). False when cancelled.
  Future<bool> saveAs(String path, String name) async =>
      await _ch.invokeMethod<bool>('saveAs', {'path': path, 'name': name}) ?? false;

  /// Lets the user pick a file; it's copied to [destPath]. False when cancelled.
  Future<bool> pick(String destPath) async => await _ch.invokeMethod<bool>('pick', {'dest': destPath}) ?? false;

  Future<void> share(String path, String name) => _ch.invokeMethod('share', {'path': path, 'name': name});

  /// Lets the user pick a folder and keeps access to it. Null when cancelled.
  Future<({String uri, String name})?> pickFolder() async {
    final r = await _ch.invokeMapMethod<String, String>('pickFolder');
    return r == null ? null : (uri: r['uri']!, name: r['name'] ?? r['uri']!);
  }

  /// Writes [path] into the folder as [name], replacing a file of that name.
  Future<void> writeToFolder(String folderUri, String name, String path) =>
      _ch.invokeMethod('writeToFolder', {'uri': folderUri, 'name': name, 'path': path});

  Future<List<String>> listFolder(String folderUri) async =>
      (await _ch.invokeListMethod<String>('listFolder', {'uri': folderUri})) ?? const [];

  Future<void> deleteFromFolder(String folderUri, String name) =>
      _ch.invokeMethod('deleteFromFolder', {'uri': folderUri, 'name': name});

  /// Runs the automatic backup every [days] days in the background (WorkManager), or stops it.
  Future<void> schedule(int? days) => _ch.invokeMethod('schedule', {'days': days});
}
