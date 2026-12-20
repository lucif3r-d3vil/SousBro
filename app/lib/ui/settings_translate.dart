import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/translation.dart';
import '../providers.dart';

/// "Auto-translate new imports to: Off / a language". Read by the import worker at every import.
class TranslationSettingsSection extends ConsumerStatefulWidget {
  const TranslationSettingsSection({super.key});

  @override
  ConsumerState<TranslationSettingsSection> createState() => _TranslationSettingsSectionState();
}

class _TranslationSettingsSectionState extends ConsumerState<TranslationSettingsSection> {
  late String? _lang = ref.read(aiSettingsStoreProvider).autoTranslateLanguage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Translation', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'Uses your AI provider, with the same fallbacks. The original recipe is always kept; '
          'switch between them on the recipe page.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: _lang ?? '',
          decoration: const InputDecoration(labelText: 'Auto-translate new imports to'),
          items: [
            const DropdownMenuItem(value: '', child: Text('Off')),
            for (final l in translationLanguages) DropdownMenuItem(value: l.code, child: Text(l.label)),
          ],
          onChanged: (v) async {
            final code = v == null || v.isEmpty ? null : v;
            await ref.read(aiSettingsStoreProvider).setAutoTranslateLanguage(code);
            setState(() => _lang = code);
          },
        ),
      ],
    );
  }
}
