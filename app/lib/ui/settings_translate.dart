import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/translation.dart';
import '../providers.dart';

/// "Auto-translate new imports to: Off / a language" and "Auto-write intros". Read by the import
/// worker at every import.
class TranslationSettingsSection extends ConsumerStatefulWidget {
  const TranslationSettingsSection({super.key});

  @override
  ConsumerState<TranslationSettingsSection> createState() => _TranslationSettingsSectionState();
}

class _TranslationSettingsSectionState extends ConsumerState<TranslationSettingsSection> {
  late String? _lang = ref.read(aiSettingsStoreProvider).autoTranslateLanguage;
  late bool _intros = ref.read(aiSettingsStoreProvider).autoWriteIntros;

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
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Auto-write intros for new imports'),
          subtitle: const Text(
            'A short "About this dish" and a few tips, marked AI-written. Uses your AI provider and fallbacks, like imports.',
          ),
          value: _intros,
          onChanged: (on) async {
            await ref.read(aiSettingsStoreProvider).setAutoWriteIntros(on);
            setState(() => _intros = on);
          },
        ),
      ],
    );
  }
}
