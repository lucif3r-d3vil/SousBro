import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import '../settings/ai_settings.dart';

/// Settings > Fallbacks: the order of providers (every one with a stored key is tried), Gemini's
/// fallback models, and whether automatic fallbacks may use paid models (off by default).
class FallbackSettingsSection extends ConsumerStatefulWidget {
  const FallbackSettingsSection({super.key});

  @override
  ConsumerState<FallbackSettingsSection> createState() => _FallbackSettingsSectionState();
}

class _FallbackSettingsSectionState extends ConsumerState<FallbackSettingsSection> {
  List<AiProvider> _order = const [];
  List<String> _models = const [];
  Set<String>? _available;
  bool _allowPaid = false;
  AiProvider? _selected;
  final _hasKey = <AiProvider, bool>{};

  AiSettingsStore get _store => ref.read(aiSettingsStoreProvider);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final selected = (await _store.loadFresh()).provider;
    final keys = ref.read(apiKeyStoreProvider);
    for (final p in AiProvider.values) {
      _hasKey[p] = await keys.read(p) != null;
    }
    if (!mounted) return;
    setState(() {
      _selected = selected;
      _order = _store.fallbackOrder;
      _models = _store.geminiFallbackModels;
      _available = _store.geminiAvailableModels;
      _allowPaid = _store.allowPaidFallbacks;
    });
  }

  Future<void> _setModels(List<String> models) async {
    await _store.setGeminiFallbackModels(models);
    setState(() => _models = _store.geminiFallbackModels);
  }

  Future<void> _addModel() async {
    final available = (_available?.toList() ?? [])..removeWhere(_models.contains);
    available.sort();
    final controller = TextEditingController();
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Add a Gemini fallback model'),
        content: available.isEmpty
            ? TextField(
                controller: controller,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Model',
                  helperText: 'Tap Test in the Gemini settings to list the models your key has.',
                ),
              )
            : SizedBox(
                width: double.maxFinite,
                height: 320,
                child: ListView(
                  children: [
                    for (final m in available)
                      ListTile(title: Text(m), dense: true, onTap: () => Navigator.of(context).pop(m)),
                  ],
                ),
              ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
          if (available.isEmpty)
            TextButton(onPressed: () => Navigator.of(context).pop(controller.text.trim()), child: const Text('Add')),
        ],
      ),
    );
    controller.dispose();
    if (picked != null && picked.isNotEmpty && !_models.contains(picked)) await _setModels([..._models, picked]);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final available = _available;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Fallbacks', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'When the AI is busy, SousBro retries, then tries other models and providers. '
          'Your selected provider${_selected == null ? '' : ' (${_selected!.label})'} is always tried first, '
          'then the others below that have a key.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Text('Fallback order', style: theme.textTheme.labelLarge),
        ReorderableListView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          onReorderItem: (from, to) async {
            final order = [..._order];
            order.insert(to, order.removeAt(from));
            await _store.setFallbackOrder(order);
            setState(() => _order = order);
          },
          children: [
            for (final (i, p) in _order.indexed)
              ListTile(
                key: ValueKey(p),
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(p.label),
                subtitle: Text(
                  _hasKey[p] == true ? (p == _selected ? 'Key stored · selected' : 'Key stored') : 'No key: skipped',
                ),
                trailing: ReorderableDragStartListener(index: i, child: const Icon(Icons.drag_handle)),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Text('Gemini fallback models', style: theme.textTheme.labelLarge),
        const SizedBox(height: 4),
        Text(
          available == null
              ? 'Tried after your Gemini model. Tap Test above (with Gemini selected) to check them against your key.'
              : 'Tried after your Gemini model. Models your key does not have are skipped.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final m in _models)
              InputChip(
                label: Text(available != null && !available.contains(m) ? '$m (not available)' : m),
                onDeleted: () => _setModels([..._models]..remove(m)),
              ),
            ActionChip(avatar: const Icon(Icons.add, size: 18), label: const Text('Add'), onPressed: _addModel),
            if (_models.join() != AiSettingsStore.defaultGeminiFallbackModels.join())
              ActionChip(
                label: const Text('Reset'),
                onPressed: () => _setModels(AiSettingsStore.defaultGeminiFallbackModels),
              ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Allow paid models in fallbacks'),
          subtitle: const Text(
            'Off: fallbacks only use free models (OpenRouter ":free" or zero-price models, and Gemini with your own key). '
            'Your selected provider and model are always used as set.',
          ),
          value: _allowPaid,
          onChanged: (v) async {
            await _store.setAllowPaidFallbacks(v);
            setState(() => _allowPaid = v);
          },
        ),
      ],
    );
  }
}
