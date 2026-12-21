import 'package:flutter/material.dart';

import '../data/diet_mark.dart';
import 'diet_mark_badge.dart';
import 'format.dart';

/// Time, servings, cuisine and the veg/non-veg mark, as small pills. Used on the recipe page
/// and (with [compact]) on the home list cards.
class RecipeChips extends StatelessWidget {
  const RecipeChips({
    super.key,
    this.minutes,
    this.servings,
    this.cuisine,
    this.mark,
    this.markIsGuess = true,
    this.onMarkTap,
    this.compact = false,
  });

  final int? minutes;
  final double? servings;
  final String? cuisine;
  final DietMark? mark;

  /// The mark comes from the ingredients, not the user.
  final bool markIsGuess;

  /// Tap on the mark to change it (recipe page only).
  final VoidCallback? onMarkTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final pills = [
      if (mark case final m?)
        _Pill(
          leading: DietMarkBadge(mark: m, size: compact ? 14 : 16),
          label: compact ? null : m.label,
          tooltip: markIsGuess ? '${m.label} (from the ingredients). Tap to change.' : m.label,
          onTap: onMarkTap,
          compact: compact,
        ),
      if (minutes case final t? when t > 0) _Pill(icon: Icons.schedule, label: formatMinutes(t), compact: compact),
      if (servings case final s? when s > 0)
        _Pill(
          icon: Icons.people_outline,
          label: compact ? formatQuantity(s) : 'Serves ${formatQuantity(s)}',
          compact: compact,
        ),
      if (cuisine case final c? when c.trim().isNotEmpty) _Pill(icon: Icons.public, label: c.trim(), compact: compact),
    ];
    if (pills.isEmpty) return const SizedBox.shrink();
    return Wrap(spacing: compact ? 4 : 8, runSpacing: compact ? 4 : 8, children: pills);
  }
}

/// "45 min", "1 h 30 min".
String formatMinutes(int m) {
  if (m < 60) return '$m min';
  final h = m ~/ 60, r = m % 60;
  return r == 0 ? '$h h' : '$h h $r min';
}

class _Pill extends StatelessWidget {
  const _Pill({this.icon, this.leading, this.label, this.tooltip, this.onTap, required this.compact});
  final IconData? icon;
  final Widget? leading;
  final String? label;
  final String? tooltip;
  final VoidCallback? onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = (compact ? theme.textTheme.labelSmall : theme.textTheme.labelLarge)?.copyWith(
      color: scheme.onSecondaryContainer,
    );
    Widget pill = Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 10, vertical: compact ? 2 : 6),
      decoration: BoxDecoration(color: scheme.secondaryContainer, borderRadius: BorderRadius.circular(99)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?leading,
          if (icon case final i?) Icon(i, size: compact ? 12 : 16, color: scheme.onSecondaryContainer),
          if (label case final l?) ...[SizedBox(width: compact ? 3 : 6), Text(l, style: style)],
          if (onTap != null) ...[
            const SizedBox(width: 2),
            Icon(Icons.arrow_drop_down, size: 18, color: scheme.onSecondaryContainer),
          ],
        ],
      ),
    );
    if (onTap != null) {
      pill = InkWell(borderRadius: BorderRadius.circular(99), onTap: onTap, child: pill);
    }
    return tooltip == null ? pill : Tooltip(message: tooltip!, child: pill);
  }
}

/// "🧺 Ingredients": a section title with its icon.
class SectionHeader extends StatelessWidget {
  const SectionHeader({super.key, required this.icon, required this.title, this.trailing});
  final IconData icon;
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(color: theme.colorScheme.primaryContainer, borderRadius: BorderRadius.circular(10)),
          child: Icon(icon, size: 20, color: theme.colorScheme.onPrimaryContainer),
        ),
        const SizedBox(width: 10),
        Expanded(child: Text(title, style: theme.textTheme.titleLarge)),
        ?trailing,
      ],
    );
  }
}
