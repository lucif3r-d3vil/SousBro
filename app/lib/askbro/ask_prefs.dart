import 'package:shared_preferences/shared_preferences.dart';

import 'ask_query.dart';

/// Settings > Preferences: the diet and avoid list Ask Bro starts with. Not secret
/// (shared_preferences), and both go in backups.
class AskBroPrefs {
  AskBroPrefs(this._prefs);
  final SharedPreferences _prefs;

  static const dietKey = 'pref_diet';
  static const avoidKey = 'pref_avoid';

  AskDiet? get diet => AskDiet.fromKey(_prefs.getString(dietKey));
  Future<void> setDiet(AskDiet? d) => d == null ? _prefs.remove(dietKey) : _prefs.setString(dietKey, d.key);

  List<String> get avoid => _prefs.getStringList(avoidKey) ?? const [];
  Future<void> setAvoid(Iterable<String> items) => _prefs.setStringList(avoidKey, cleanList(items));

  /// Trimmed, no blanks, no duplicates (case ignored), in the order given.
  static List<String> cleanList(Iterable<String> items) {
    final seen = <String>{};
    return [
      for (final s in items.map((s) => s.trim()))
        if (s.isNotEmpty && seen.add(s.toLowerCase())) s,
    ];
  }
}
