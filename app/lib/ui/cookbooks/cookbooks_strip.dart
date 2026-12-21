import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../cookbooks/cookbook_providers.dart';
import '../../cookbooks/smart.dart';
import 'cookbook_widgets.dart';

/// Home: a row of cookbooks above the recipes (smart ones first, then the user's), with
/// "See all" and a "New" card.
class CookbooksStrip extends ConsumerWidget {
  const CookbooksStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final books = ref.watch(cookbooksProvider).value ?? const [];
    final smart = ref.watch(visibleSmartProvider);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 4, 0),
          child: Row(
            children: [
              Expanded(child: Text('Cookbooks', style: theme.textTheme.titleMedium)),
              TextButton(onPressed: () => context.push('/cookbooks'), child: const Text('See all')),
            ],
          ),
        ),
        SizedBox(
          height: 150,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              for (final s in smart) _Sized(child: SmartCookbookCard(smart: s)),
              for (final b in books)
                _Sized(
                  child: CookbookCard(
                    name: b.name,
                    count: b.count,
                    emoji: b.emoji,
                    path: b.cover.path,
                    url: b.cover.url,
                    onTap: () => context.push('/cookbook/${b.id}'),
                  ),
                ),
              _Sized(
                child: Card(
                  margin: EdgeInsets.zero,
                  child: InkWell(
                    onTap: () async {
                      final id = await createCookbookFlow(context, ref);
                      if (id != null && context.mounted) context.push('/cookbook/$id');
                    },
                    child: const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [Icon(Icons.add), SizedBox(height: 4), Text('New cookbook')],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Sized extends StatelessWidget {
  const _Sized({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 10),
    child: SizedBox(width: 120, child: child),
  );
}

/// A smart cookbook's card: its first recipe's picture and a live count.
class SmartCookbookCard extends ConsumerWidget {
  const SmartCookbookCard({super.key, required this.smart, this.onLongPress});
  final SmartCookbook smart;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(smartRecipesProvider(smart)).value ?? const [];
    final first = list.where((r) => r.imagePath != null || r.imageUrl != null).firstOrNull;
    return CookbookCard(
      name: smart.label,
      count: list.length,
      emoji: smart.emoji,
      path: first?.imagePath,
      url: first?.imageUrl,
      smart: true,
      onTap: () => context.push('/cookbook/${smart.id}'),
      onLongPress: onLongPress,
    );
  }
}
