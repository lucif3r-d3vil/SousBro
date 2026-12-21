/// What the user told Bro. Every field is optional: a skipped question is null (or empty).
library;

enum Mood {
  comfort('Comfort food', '🍲'),
  light('Light & healthy', '🥗'),
  celebration('Celebration', '🎉'),
  lazy('Lazy & quick', '🛋️'),
  adventurous('Adventurous', '🧭');

  const Mood(this.label, this.emoji);
  final String label;
  final String emoji;

  /// For the AI: plain words, never a health claim to echo back.
  String get promptLabel => switch (this) {
    comfort => 'comfort food',
    light => 'light and fresh, not heavy',
    celebration => 'something special to celebrate',
    lazy => 'lazy and quick, minimal effort',
    adventurous => 'adventurous, something new to them',
  };
}

enum AskDiet {
  veg('veg', 'Veg'),
  nonVeg('nonveg', 'Non-veg'),
  eggetarian('eggetarian', 'Eggetarian'),
  vegan('vegan', 'Vegan'),
  jain('jain', 'Jain');

  const AskDiet(this.key, this.label);
  final String key;
  final String label;

  static AskDiet? fromKey(String? key) => values.where((d) => d.key == key).firstOrNull;

  /// For the AI prompt: what this diet means, spelled out.
  String get rule => switch (this) {
    veg => 'vegetarian: no meat, poultry, fish, seafood or eggs (dairy is fine)',
    nonVeg => 'eats everything, including meat, fish and eggs',
    eggetarian => 'vegetarian plus eggs: no meat, poultry, fish or seafood',
    vegan => 'vegan: no meat, fish, eggs, dairy (milk, paneer, ghee, butter, curd, cream, cheese) or honey',
    jain =>
      'Jain: vegetarian, no eggs, and no onion, garlic, ginger or other root vegetables '
          '(potato, carrot, beetroot, radish, sweet potato, yam)',
  };
}

enum Taste {
  spicy('Spicy', '🌶️'),
  tangy('Tangy', '🍋'),
  sweet('Sweet', '🍯'),
  mild('Mild', '🥛');

  const Taste(this.label, this.emoji);
  final String label;
  final String emoji;
}

enum TimeLimit {
  quick(15, '≤ 15 min'),
  half(30, '≤ 30 min'),
  relaxed(null, '60+ min');

  const TimeLimit(this.maxMin, this.label);

  /// Null: no limit ("I've got time").
  final int? maxMin;
  final String label;
}

enum Meal {
  breakfast('Breakfast'),
  lunch('Lunch'),
  dinner('Dinner'),
  snack('Snack');

  const Meal(this.label);
  final String label;
}

class AskQuery {
  const AskQuery({
    this.mood,
    this.diet,
    this.taste,
    this.time,
    this.meal,
    this.people,
    this.cuisine,
    this.avoid = const [],
    this.onHand = const [],
    this.note,
    this.mainlyOnHand = false,
  });

  final Mood? mood;
  final AskDiet? diet;
  final Taste? taste;
  final TimeLimit? time;
  final Meal? meal;
  final int? people;
  final String? cuisine;

  /// Allergies and dislikes: a hard exclude, offline and for the AI.
  final List<String> avoid;

  /// "What's in your fridge?" (pantry staples are added when scoring, not stored here).
  final List<String> onHand;

  /// Anything else the user typed ("something with rice").
  final String? note;

  /// "What can I cook?": ideas should use mainly [onHand] plus staples.
  final bool mainlyOnHand;

  AskQuery copyWith({
    Object? mood = _keep,
    Object? diet = _keep,
    Object? taste = _keep,
    Object? time = _keep,
    Object? meal = _keep,
    Object? people = _keep,
    Object? cuisine = _keep,
    List<String>? avoid,
    List<String>? onHand,
    Object? note = _keep,
    bool? mainlyOnHand,
  }) => AskQuery(
    mood: mood == _keep ? this.mood : mood as Mood?,
    diet: diet == _keep ? this.diet : diet as AskDiet?,
    taste: taste == _keep ? this.taste : taste as Taste?,
    time: time == _keep ? this.time : time as TimeLimit?,
    meal: meal == _keep ? this.meal : meal as Meal?,
    people: people == _keep ? this.people : people as int?,
    cuisine: cuisine == _keep ? this.cuisine : cuisine as String?,
    avoid: avoid ?? this.avoid,
    onHand: onHand ?? this.onHand,
    note: note == _keep ? this.note : note as String?,
    mainlyOnHand: mainlyOnHand ?? this.mainlyOnHand,
  );

  static const _keep = Object();

  /// What the AI gets, as data (between delimiters). Skipped answers are left out.
  Map<String, Object?> toPromptJson({List<String> staples = const []}) => {
    'mood': ?mood?.promptLabel,
    'diet': ?diet?.rule,
    'taste': ?taste?.label,
    'max_total_minutes': ?time?.maxMin,
    'meal': ?meal?.label,
    'people': ?people,
    'cuisine': ?_clean(cuisine),
    'never_use': ?(avoid.isEmpty ? null : avoid),
    'ingredients_on_hand': ?(onHand.isEmpty ? null : onHand),
    'pantry_staples': ?(mainlyOnHand && staples.isNotEmpty ? staples : null),
    'use_mainly_on_hand': ?(mainlyOnHand ? true : null),
    'other_wishes': ?_clean(note),
  };

  static String? _clean(String? s) => s == null || s.trim().isEmpty ? null : s.trim();
}
