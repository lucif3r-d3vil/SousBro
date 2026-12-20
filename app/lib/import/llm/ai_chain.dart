import 'package:dio/dio.dart';

import '../../settings/ai_settings.dart';
import 'client.dart';
import 'model_catalog.dart';
import 'retry.dart';
import 'trace.dart';

/// Every provider the user has a key for, in the order to try them: the selected provider
/// first, then Settings > Fallback order. Plus the Gemini fallback models and the paid rule.
class AiChain {
  const AiChain({
    required this.providers,
    this.selected,
    this.geminiFallbackModels = const [],
    this.geminiAvailable,
    this.allowPaid = false,
  });

  /// Just one provider and model, no fallbacks.
  factory AiChain.single(AiConfig ai) => AiChain(providers: [ai], selected: ai.provider);

  /// Never empty.
  final List<AiConfig> providers;

  /// The provider picked in Settings. Its own model is the user's choice; every other provider
  /// and model is a fallback, so paid ones are skipped unless [allowPaid].
  final AiProvider? selected;
  final List<String> geminiFallbackModels;

  /// Gemini models this key can use (checked in Settings > Test), or null if never checked.
  final Set<String>? geminiAvailable;
  final bool allowPaid;

  AiConfig get primary => providers.first;
  AiConfig? get gemini => _first(AiProvider.gemini);
  AiConfig? get openRouter => _first(AiProvider.openRouter);

  AiConfig? _first(AiProvider p) {
    for (final c in providers) {
      if (c.provider == p) return c;
    }
    return null;
  }

  bool isSelected(AiConfig c) => c.provider == selected;

  /// The user's Gemini model, then the fallback models this key has (all of them if unchecked).
  List<String> get geminiModels {
    final g = gemini;
    if (g == null) return const [];
    final available = geminiAvailable;
    return {
      g.model,
      for (final m in geminiFallbackModels)
        if (available == null || available.contains(m)) m,
    }.toList();
  }

  /// For the Details header.
  String describe() => [
    for (final c in providers)
      switch (c.provider) {
        AiProvider.gemini => 'Gemini (${geminiModels.join(', ')})',
        AiProvider.openRouter =>
          'OpenRouter (${isSelected(c)
              ? c.model
              : allowPaid
              ? c.model
              : '${c.model}, free models only'})',
        AiProvider.custom => 'Custom (${c.model}${isSelected(c) || allowPaid ? '' : ', skipped: pricing unknown'})',
      },
  ].join(' → ');
}

/// The chain from Settings and the stored keys, read from disk (never a stale cached copy).
/// Null when no provider has both a key and complete settings.
Future<AiChain?> loadAiChain(AiSettingsStore store, ApiKeyStore keys) async {
  final selected = (await store.loadFresh()).provider;
  final order = [selected, ...store.fallbackOrder.where((p) => p != selected)];
  final providers = <AiConfig>[];
  for (final p in order) {
    final s = store.load(p);
    if (s.problem != null) continue;
    final key = await keys.read(p);
    if (key == null) continue;
    providers.add(AiConfig(baseUrl: normalizeBaseUrl(s.baseUrl), model: s.model.trim(), apiKey: key, provider: p));
  }
  if (providers.isEmpty) return null;
  return AiChain(
    providers: providers,
    selected: selected,
    geminiFallbackModels: store.geminiFallbackModels,
    geminiAvailable: store.geminiAvailableModels,
    allowPaid: store.allowPaidFallbacks,
  );
}

/// Who to name in "… is busy, retrying (2/3)".
String busyName(AiProvider p) => switch (p) {
  AiProvider.gemini => 'Google',
  AiProvider.openRouter => 'OpenRouter',
  AiProvider.custom => 'The AI provider',
};

/// Builds the candidates for one import's AI steps. Caches OpenRouter's model list per import.
class AiSteps {
  AiSteps(this.chain, {required this.trace, required this.textClient, required this.catalogDio, this.cancelToken});

  final AiChain chain;
  final AiTrace trace;
  final ChatJsonClient Function(AiConfig config, AiTrace trace) textClient;
  final Dio catalogDio;
  final CancelToken? cancelToken;

  Future<List<OpenRouterModel>>? _all;
  Future<List<OpenRouterModel>>? _video;

  Future<List<OpenRouterModel>> openRouterModels({bool videoOnly = false}) {
    Future<List<OpenRouterModel>> load() async {
      final models = await fetchOpenRouterModels(catalogDio, videoOnly: videoOnly, cancelToken: cancelToken);
      trace.add(
        'OpenRouter models${videoOnly ? ' (video input)' : ''}: ${models.length}, '
        '${models.where((m) => m.isFree).length} free',
      );
      return models;
    }

    return videoOnly ? (_video ??= load()) : (_all ??= load());
  }

  /// May [c]'s own model run without asking? The selected provider's model is the user's choice;
  /// any other is a fallback: Gemini (own key, free tier) yes, OpenRouter only if free, custom
  /// only if paid fallbacks are allowed.
  Future<String?> _paidSkip(AiConfig c) async {
    if (chain.isSelected(c) || chain.allowPaid || c.provider == AiProvider.gemini) return null;
    if (c.provider == AiProvider.custom) return 'pricing unknown (custom provider)';
    if (c.model.endsWith(':free')) return null;
    try {
      final m = (await openRouterModels()).where((m) => m.id == c.model).firstOrNull;
      return m != null && m.isFree ? null : 'paid model';
    } on LlmError catch (e) {
      return 'could not check the price (${e.message})';
    }
  }

  /// Text-only steps (caption, web page, OCR text): every provider and model in order.
  List<AiCandidate> text() => [
    for (final c in chain.providers)
      if (c.provider == AiProvider.gemini)
        for (final m in chain.geminiModels)
          AiCandidate(
            label: 'Gemini $m',
            who: busyName(c.provider),
            open: () async => (textClient(c.withModel(m), trace), null),
          )
      else
        AiCandidate(
          label: '${c.provider.label} ${c.model}',
          who: busyName(c.provider),
          open: () async {
            final skip = await _paidSkip(c);
            return skip == null ? (textClient(c, trace), null) : (null, skip);
          },
        ),
  ];
}
