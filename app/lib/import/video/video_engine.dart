/// yt-dlp updates for the video engine: a Settings toggle (on by default) and a weekly check
/// that runs when a video import starts, so nothing runs in the background.
///
/// Updates download from api.github.com / github.com (yt-dlp's releases), the only hosts the app
/// talks to besides the AI provider and the links the user shares. F-Droid builds pass
/// `--dart-define=SOUSBRO_FDROID=true`, which turns the toggle off by default.
library;

import 'package:shared_preferences/shared_preferences.dart';

import 'video_bridge.dart';

const fdroidBuild = bool.fromEnvironment('SOUSBRO_FDROID');
const autoUpdateInterval = Duration(days: 7);

class VideoEngineSettings {
  VideoEngineSettings(this._prefs);
  final SharedPreferences _prefs;

  static const _autoKey = 'video_auto_update';
  static const _lastCheckKey = 'video_last_update_check';

  /// Re-reads shared_preferences (each Flutter engine caches its own copy).
  Future<void> reload() => _prefs.reload();

  bool get autoUpdate => _prefs.getBool(_autoKey) ?? !fdroidBuild;
  Future<void> setAutoUpdate(bool on) => _prefs.setBool(_autoKey, on);

  DateTime? get lastCheck {
    final ms = _prefs.getInt(_lastCheckKey);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  Future<void> setLastCheck(DateTime t) => _prefs.setInt(_lastCheckKey, t.toUtc().millisecondsSinceEpoch);
}

class VideoEngine {
  VideoEngine(this.bridge, this.settings, {DateTime Function()? now}) : _now = now ?? DateTime.now;
  final VideoBridge bridge;
  final VideoEngineSettings settings;
  final DateTime Function() _now;

  bool get autoUpdateDue {
    if (!settings.autoUpdate) return false;
    final last = settings.lastCheck;
    return last == null || _now().difference(last) >= autoUpdateInterval;
  }

  /// The weekly check. Never fails the import: an offline or failed check is skipped and
  /// tried again next week. Call after [VideoBridge.ensureReady].
  Future<void> maybeAutoUpdate(void Function(String stage) onStage) async {
    await settings.reload(); // the toggle may have changed in another engine (the app)
    if (!autoUpdateDue) return;
    onStage('checking for video engine updates');
    try {
      await bridge.update();
    } on Object {
      // keep the bundled or last good yt-dlp
    }
    await settings.setLastCheck(_now());
  }

  /// "Update video engine" in Settings. Throws [VideoBridgeError] on failure.
  Future<({bool updated, String? version})> updateNow() async {
    await bridge.ensureReady();
    final r = await bridge.update();
    await settings.setLastCheck(_now());
    return r;
  }
}
