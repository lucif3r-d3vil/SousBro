import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../grocery/aisles.dart';
import '../grocery/grocery_names.dart';
import '../grocery/ingredient_emoji.dart';
import '../providers.dart';

/// A category icon for an aisle (shown when we have no sure emoji).
IconData aisleIconData(Aisle a) => switch (a) {
  Aisle.vegetablesFruit => Icons.eco_outlined,
  Aisle.dairy => Icons.local_drink_outlined,
  Aisle.grainsDals => Icons.rice_bowl_outlined,
  Aisle.spicesMasalas => Icons.grain,
  Aisle.oilsCondiments => Icons.water_drop_outlined,
  Aisle.meatFish => Icons.set_meal_outlined,
  Aisle.bakery => Icons.bakery_dining_outlined,
  Aisle.other => Icons.shopping_basket_outlined,
};

/// The emoji (or aisle icon) for one ingredient, in a fixed-size box so rows line up. Null when
/// "Show ingredient emojis" is off: callers show their plain bullet instead.
class IngredientIconView extends ConsumerWidget {
  const IngredientIconView({super.key, required this.name, this.size = 22});
  final String name;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overrides = ref.watch(emojiOverridesProvider).value ?? const <String, String>{};
    final icon = ingredientIcon(name, overrides: overrides);
    return SizedBox.square(
      dimension: size + 6,
      child: Center(
        child: switch (icon) {
          EmojiIcon(:final emoji) => Text(
            emoji,
            style: TextStyle(fontSize: size, height: 1),
            semanticsLabel: '', // the name is read out next to it
          ),
          AisleIcon(:final aisle) => Icon(
            aisleIconData(aisle),
            size: size,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            semanticLabel: aisle.label,
          ),
        },
      ),
    );
  }
}

/// Emojis offered when the user changes one (they can also type any emoji).
const _choices = [
  '🧅',
  '🍅',
  '🧄',
  '🫚',
  '🌶️',
  '🫑',
  '🥔',
  '🥕',
  '🥒',
  '🍆',
  '🥦',
  '🥬',
  '🌽',
  '🍄',
  '🫛',
  '🌿',
  '🍃',
  '🍋',
  '🥥',
  '🥜',
  '🍎',
  '🍌',
  '🥭',
  '🍓',
  '🥛',
  '🧈',
  '🧀',
  '🥚',
  '🍚',
  '🫘',
  '🌾',
  '🍞',
  '🫓',
  '🍝',
  '🍗',
  '🥩',
  '🐟',
  '🦐',
  '🧂',
  '🍯',
  '🍫',
  '💧',
  '🫙',
  '🥫',
  '🍶',
  '🧊',
];

/// Long-press on an ingredient: pick its emoji (remembered for every recipe), or go back to
/// the default. Does nothing when emojis are off.
Future<void> editIngredientEmoji(BuildContext context, WidgetRef ref, String name) async {
  if (!ref.read(showEmojisProvider)) return;
  final key = normalizeName(name);
  if (key.isEmpty) return;
  final db = ref.read(databaseProvider);
  final current = ref.read(emojiOverridesProvider).value?[key];
  final typed = TextEditingController(text: current ?? '');
  final picked = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Emoji for "${displayName(name)}"', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Used for this ingredient in every recipe and the grocery list.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final e in _choices)
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => Navigator.pop(context, e),
                  child: SizedBox.square(
                    dimension: 44,
                    child: Center(child: Text(e, style: const TextStyle(fontSize: 26))),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: typed,
                  decoration: const InputDecoration(labelText: 'Or type an emoji'),
                  onSubmitted: (v) => Navigator.pop(context, v.trim()),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(onPressed: () => Navigator.pop(context, typed.text.trim()), child: const Text('Use')),
            ],
          ),
          if (current != null) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () => Navigator.pop(context, ''),
              icon: const Icon(Icons.restart_alt),
              label: const Text('Back to default'),
            ),
          ],
        ],
      ),
    ),
  );
  typed.dispose();
  if (picked == null) return;
  // Empty: back to the default. Anything long isn't an emoji.
  if (picked.isEmpty) {
    await db.setEmojiOverride(key, null);
  } else if (picked.runes.length <= 16) {
    await db.setEmojiOverride(key, picked);
  }
}
