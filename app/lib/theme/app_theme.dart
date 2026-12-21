import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../providers.dart';
import 'accent.dart';
import 'brand.dart';

export 'accent.dart';

/// Settings > Appearance. System follows the phone (Light or Dark, never AMOLED).
enum AppThemeMode {
  system('System'),
  light('Light'),
  dark('Dark'),
  amoled('AMOLED black');

  const AppThemeMode(this.label);
  final String label;

  static AppThemeMode fromName(String? name) =>
      values.firstWhere((m) => m.name == name, orElse: () => AppThemeMode.system);

  ThemeMode get themeMode => switch (this) {
    system => ThemeMode.system,
    light => ThemeMode.light,
    dark || amoled => ThemeMode.dark,
  };

  ThemeData get darkTheme => darkThemeWith(Accent.tomato);

  /// The dark theme (Dark or AMOLED) in [accent]; [wallpaper] is the phone's dark accent.
  ThemeData darkThemeWith(Accent accent, {Color? wallpaper}) =>
      BrandTheme.build(Brightness.dark, amoled: this == amoled, accent: accent, wallpaper: wallpaper);
}

const _prefsKey = 'app_theme';

/// Tells Android the theme: the splash (Android 13+, next launch) and the window behind Flutter.
@visibleForTesting
const themeChannel = MethodChannel('sousbro/theme');

Future<void> _applyPlatform(AppThemeMode mode) async {
  try {
    await themeChannel.invokeMethod<void>('apply', {'mode': mode.name});
  } on MissingPluginException {
    // not on Android
  } on PlatformException catch (e) {
    debugPrint('[sousbro] theme apply failed: ${e.code}');
  }
}

/// The chosen theme, saved in shared_preferences and applied right away (no restart).
class AppThemeController extends Notifier<AppThemeMode> {
  @override
  AppThemeMode build() => AppThemeMode.fromName(ref.watch(sharedPrefsProvider).getString(_prefsKey));

  Future<void> set(AppThemeMode mode) async {
    state = mode;
    await ref.read(sharedPrefsProvider).setString(_prefsKey, mode.name);
    await _applyPlatform(mode);
  }
}

/// At app start: keeps Android's copy (splash, window) in step with the saved choice.
Future<void> syncThemeToPlatform(SharedPreferences prefs) =>
    _applyPlatform(AppThemeMode.fromName(prefs.getString(_prefsKey)));

final appThemeProvider = NotifierProvider<AppThemeController, AppThemeMode>(AppThemeController.new);

const _accentKey = 'accent_color';

/// Settings > Appearance > Accent, saved in shared_preferences and applied right away.
class AccentController extends Notifier<Accent> {
  @override
  Accent build() => Accent.fromName(ref.watch(sharedPrefsProvider).getString(_accentKey));

  Future<void> set(Accent accent) async {
    state = accent;
    await ref.read(sharedPrefsProvider).setString(_accentKey, accent.name);
  }
}

final accentProvider = NotifierProvider<AccentController, Accent>(AccentController.new);

/// The navigation bar matches the theme's background, with readable icons.
SystemUiOverlayStyle navigationBarStyle(ThemeData theme) {
  final dark = theme.brightness == Brightness.dark;
  return SystemUiOverlayStyle(
    systemNavigationBarColor: theme.scaffoldBackgroundColor,
    systemNavigationBarDividerColor: theme.scaffoldBackgroundColor,
    systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    systemNavigationBarContrastEnforced: false,
  );
}
