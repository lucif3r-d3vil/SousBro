import 'package:shared_preferences/shared_preferences.dart';

import 'grocery_names.dart';

/// Pantry staples: items left out of generated grocery lists. Not secret: shared_preferences.
class PantryStore {
  PantryStore(this._prefs);
  final SharedPreferences _prefs;

  static const key = 'pantry_staples';

  List<String> get staples => _prefs.getStringList(key) ?? defaultPantryStaples;

  Future<void> set(Iterable<String> staples) => _prefs.setStringList(key, [
    for (final s in staples.map((s) => s.trim()).toSet())
      if (s.isNotEmpty) s,
  ]);

  Future<void> reset() => _prefs.remove(key);
}
