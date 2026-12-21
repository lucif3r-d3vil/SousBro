/// "About this dish": a short AI-written intro and a few practical tips. App-only (stored with
/// the recipe in the DB and backups, never in the Recipe JSON) and always shown as AI-written.
class RecipeIntro {
  const RecipeIntro({
    required this.text,
    this.tips = const [],
    this.model,
    required this.promptVersion,
    required this.createdAt,
  });

  final String text;
  final List<String> tips;

  /// "provider / model" that wrote it, when known.
  final String? model;
  final String promptVersion;
  final DateTime createdAt;

  Map<String, Object?> toJson() => {
    'text': text,
    'tips': tips,
    'model': model,
    'prompt_version': promptVersion,
    'created_at': createdAt.toUtc().toIso8601String(),
  };

  /// Null for anything that isn't a well-formed intro (a damaged backup, say).
  static RecipeIntro? tryFromJson(Object? j) {
    if (j is! Map) return null;
    final text = j['text'];
    final created = j['created_at'] is String ? DateTime.tryParse(j['created_at'] as String) : null;
    if (text is! String || text.trim().isEmpty || created == null) return null;
    final tips = j['tips'];
    return RecipeIntro(
      text: text,
      tips: [
        if (tips is List)
          for (final t in tips)
            if (t is String && t.trim().isNotEmpty) t,
      ],
      model: j['model'] as String?,
      promptVersion: j['prompt_version'] is String ? j['prompt_version'] as String : '?',
      createdAt: created.toUtc(),
    );
  }
}
