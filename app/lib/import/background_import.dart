import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps an in-app import alive when the user switches apps: an Android foreground service
/// (dataSync) with an ongoing "Importing recipe…" notification and a Cancel action
/// (`ImportForegroundService.kt`). Without it, Android and HyperOS may cut the app's network
/// partway through a long upload. The import itself still runs here in Dart.
///
/// Every call is best effort: if the platform side is missing or refuses, the import just runs
/// without the notification.
class BackgroundImport {
  BackgroundImport([MethodChannel? channel]) : _ch = channel ?? const MethodChannel('sousbro/background_import') {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'cancel') _onCancel?.call();
    });
  }

  final MethodChannel _ch;
  VoidCallback? _onCancel;

  /// Starts the service. [onCancel] runs when the user taps Cancel in the notification.
  /// Asks for notification permission first (Android 13+; denying it doesn't stop the import).
  Future<void> start(String text, {required VoidCallback onCancel}) async {
    _onCancel = onCancel;
    await _call('requestPermission');
    await _call('start', {'text': text});
  }

  Future<void> update(String text) => _call('update', {'text': text});

  /// Stops the service. With a [title], leaves a tappable result notification ("Recipe ready to
  /// review"); tapping it brings the app, with its review screen, to the front.
  Future<void> finish({String? title, String text = ''}) {
    _onCancel = null;
    return _call('finish', {'title': title, 'text': text});
  }

  /// Removes a result notification the user no longer needs (the app is open again).
  Future<void> clearResult() => _call('clearResult');

  /// Opens the system app-info screen, where battery usage can be set to "No restrictions".
  Future<void> openAppSettings() => _call('openAppSettings');

  Future<void> _call(String method, [Map<String, Object?>? args]) async {
    try {
      await _ch.invokeMethod<Object?>(method, args);
    } on MissingPluginException {
      // Not on Android (or in a test without a handler).
    } on PlatformException catch (e) {
      debugPrint('[sousbro] background import $method failed: ${e.code}');
    }
  }
}
