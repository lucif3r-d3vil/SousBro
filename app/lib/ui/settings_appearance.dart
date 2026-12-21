import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import '../theme/app_theme.dart';

/// Settings > Appearance: theme (System / Light / Dark / AMOLED black), accent colour and
/// ingredient emojis. Everything applies at once.
class AppearanceSettingsSection extends ConsumerWidget {
  const AppearanceSettingsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final mode = ref.watch(appThemeProvider);
    final accent = ref.watch(accentProvider);
    final dark = theme.brightness == Brightness.dark;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Appearance', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'System follows your phone (light or dark). AMOLED black uses pure black, which saves '
          'power on OLED screens.',
          style: theme.textTheme.bodySmall,
        ),
        RadioGroup<AppThemeMode>(
          groupValue: mode,
          onChanged: (m) {
            if (m != null) ref.read(appThemeProvider.notifier).set(m);
          },
          child: Column(
            children: [
              for (final m in AppThemeMode.values)
                RadioListTile<AppThemeMode>(contentPadding: EdgeInsets.zero, value: m, title: Text(m.label)),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Text('Accent', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(
          'Wallpaper colours follow your phone on Android 12 and later; elsewhere they fall back to Tomato.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final a in Accent.values)
              ChoiceChip(
                selected: a == accent,
                onSelected: (_) => ref.read(accentProvider.notifier).set(a),
                avatar: a == Accent.wallpaper
                    ? const Icon(Icons.wallpaper, size: 18)
                    : CircleAvatar(backgroundColor: dark ? a.dark : a.light, radius: 9),
                label: Text(a.label),
              ),
          ],
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Show ingredient emojis'),
          subtitle: const Text(
            'In recipes, cook mode and the grocery list. Long-press an ingredient to change its emoji.',
          ),
          value: ref.watch(showEmojisProvider),
          onChanged: (on) => ref.read(showEmojisProvider.notifier).set(on),
        ),
      ],
    );
  }
}
