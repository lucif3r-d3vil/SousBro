import 'package:flutter/material.dart';

/// "AI-created recipe, not tested": on the recipe page and in the editor until the user edits
/// and saves it. [warnings] are diet or avoid-list breaks that survived a regeneration.
class AiCreatedBanner extends StatelessWidget {
  const AiCreatedBanner({super.key, this.warnings = const []});
  final List<String> warnings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final warn = warnings.isNotEmpty;
    final bg = warn ? theme.colorScheme.errorContainer : theme.colorScheme.tertiaryContainer;
    final fg = warn ? theme.colorScheme.onErrorContainer : theme.colorScheme.onTertiaryContainer;
    return Container(
      key: const Key('ai-created-banner'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(warn ? Icons.warning_amber_rounded : Icons.auto_awesome_outlined, color: fg),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    children: [
                      const TextSpan(
                        text: 'AI-created recipe, not tested. ',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const TextSpan(
                        text:
                            'Bro wrote this one and nobody has cooked it yet. Check quantities, times and '
                            'allergens, then edit and save it to clear this note.',
                      ),
                    ],
                  ),
                  style: theme.textTheme.bodyMedium?.copyWith(color: fg),
                ),
                if (warn) ...[
                  const SizedBox(height: 8),
                  Text(
                    "Heads up: this still doesn't fit your rules:",
                    style: theme.textTheme.bodyMedium?.copyWith(color: fg, fontWeight: FontWeight.w600),
                  ),
                  for (final w in warnings)
                    Text(
                      '• $w',
                      key: const Key('ai-warning'),
                      style: theme.textTheme.bodyMedium?.copyWith(color: fg),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
