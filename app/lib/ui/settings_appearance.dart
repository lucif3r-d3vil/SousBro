import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/app_theme.dart';

/// Settings > Appearance: System / Light / Dark / AMOLED black. Applies at once.
class AppearanceSettingsSection extends ConsumerWidget {
  const AppearanceSettingsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final mode = ref.watch(appThemeProvider);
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
      ],
    );
  }
}
