import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What the import service reports about one queued import while the app is open.
class ImportEvent {
  const ImportEvent(this.type, this.id, [this.text]);

  /// progress | ok | failed | cancelled
  final String type;
  final String? id;
  final String? text;

  bool get isFinal => type != 'progress';
}

/// The app's side of ImportForegroundService.kt: every import (shared or pasted) runs there, in
/// the import worker engine, one at a time. Results land in the import inbox; this class only
/// queues, cancels and listens.
class BackgroundImport {
  BackgroundImport([MethodChannel? channel]) : _ch = channel ?? const MethodChannel('sousbro/background_import') {
    _ch.setMethodCallHandler((call) async {
      if (call.method != 'event') return;
      final a = (call.arguments as Map).cast<String, Object?>();
      _events.add(ImportEvent(a['type']! as String, a['id'] as String?, a['text'] as String?));
    });
  }

  final MethodChannel _ch;
  final _events = StreamController<ImportEvent>.broadcast();

  /// Progress and results of queued imports (while the app is open).
  Stream<ImportEvent> get events => _events.stream;

  /// Queues [url] as an import named [id] ([source] "paste", or "share" for a retry of a shared one). Asks for notification permission first
  /// (Android 13+; denying it doesn't stop the import). False if the service couldn't start.
  Future<bool> enqueue(String id, String url, {String source = 'paste'}) async {
    await _call('requestPermission');
    return await _call<bool>('enqueue', {'id': id, 'url': url, 'source': source}) ?? false;
  }

  Future<void> cancel(String id) => _call('cancel', {'id': id});

  /// Cancels the running import and every waiting one; the service stops once its queue is empty.
  Future<void> cancelAll() => _call('cancelAll');

  /// Removes the result notification of import [id] (its result is open in the app).
  Future<void> clearResult(String id) => _call('clearResult', {'id': id});

  /// Opens the system app-info screen, where battery usage can be set to "No restrictions".
  Future<void> openAppSettings() => _call('openAppSettings');

  Future<T?> _call<T>(String method, [Map<String, Object?>? args]) async {
    try {
      return await _ch.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null; // not on Android
    } on PlatformException catch (e) {
      debugPrint('[sousbro] background import $method failed: ${e.code}');
      return null;
    }
  }
}
