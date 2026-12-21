import 'package:flutter/material.dart';

import '../../cookbooks/smart.dart';
import '../../cookbooks/sort_filter.dart';
import '../../data/diet_mark.dart';
import '../../data/recipe.dart';

/// One row of chips: sort (when [onSort] is set), veg/non-veg, time, cuisine and source. Each
/// opens a short menu; the cuisine and source chips only offer what [recipes] has.
class RecipeFilterBar extends StatelessWidget {
  const RecipeFilterBar({
    super.key,
    required this.recipes,
    required this.filter,
    required this.onChanged,
    this.sort,
    this.onSort,
    this.showSource = true,
  });

  final List<RecipeSummary> recipes;
  final RecipeFilter filter;
  final ValueChanged<RecipeFilter> onChanged;
  final RecipeSort? sort;
  final ValueChanged<RecipeSort>? onSort;
  final bool showSource;

  @override
  Widget build(BuildContext context) {
    final cuisines = cuisinesIn(recipes);
    final sources = sourcesIn(recipes);
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        children: [
          if (sort != null && onSort != null)
            _MenuChip<RecipeSort>(
              icon: Icons.sort,
              label: 'Sort: ${sort!.label}',
              active: false,
              options: {for (final s in RecipeSort.values) s: s.label},
              onSelected: (s) => onSort!(s!),
            ),
          _MenuChip<DietMark>(
            label: filter.diet?.label ?? 'Veg / non-veg',
            active: filter.diet != null,
            options: {null: 'Any', for (final d in DietMark.values) d: d.label},
            onSelected: (d) => onChanged(filter.copyWith(diet: d)),
          ),
          _MenuChip<TimeLimit>(
            label: filter.time?.label ?? 'Time',
            active: filter.time != null,
            options: {null: 'Any time', for (final t in TimeLimit.values) t: t.label},
            onSelected: (t) => onChanged(filter.copyWith(time: t)),
          ),
          if (cuisines.isNotEmpty || filter.cuisine != null)
            _MenuChip<String>(
              label: filter.cuisine ?? 'Cuisine',
              active: filter.cuisine != null,
              options: {
                null: 'Any cuisine',
                for (final c in {...cuisines, ?filter.cuisine}) c: c,
              },
              onSelected: (c) => onChanged(filter.copyWith(cuisine: c)),
            ),
          if (showSource && (sources.length > 1 || filter.source != null))
            _MenuChip<RecipeSource>(
              label: filter.source?.label ?? 'Source',
              active: filter.source != null,
              options: {
                null: 'Any source',
                for (final s in {...sources, ?filter.source}) s: s.label,
              },
              onSelected: (s) => onChanged(filter.copyWith(source: s)),
            ),
          if (!filter.isEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: ActionChip(
                avatar: const Icon(Icons.close, size: 16),
                label: const Text('Clear'),
                onPressed: () => onChanged(const RecipeFilter()),
              ),
            ),
        ],
      ),
    );
  }
}

class _MenuChip<T> extends StatelessWidget {
  const _MenuChip({
    required this.label,
    required this.active,
    required this.options,
    required this.onSelected,
    this.icon,
  });

  final String label;
  final bool active;
  final Map<T?, String> options;
  final ValueChanged<T?> onSelected;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: MenuAnchor(
      menuChildren: [
        for (final MapEntry(:key, :value) in options.entries)
          MenuItemButton(onPressed: () => onSelected(key), child: Text(value)),
      ],
      builder: (context, controller, _) => FilterChip(
        avatar: icon == null ? null : Icon(icon, size: 16),
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: [Text(label), const Icon(Icons.arrow_drop_down, size: 18)],
        ),
        selected: active,
        showCheckmark: false,
        onSelected: (_) => controller.isOpen ? controller.close() : controller.open(),
      ),
    ),
  );
}
