import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';

/// A recipe's picture: the user's own photo ([imagePath], a file in app storage) when set,
/// else the source's [url]. Quiet placeholder when there's neither, it fails, or we're offline.
class RecipeImage extends ConsumerWidget {
  const RecipeImage({super.key, required this.url, this.imagePath, this.iconSize = 32});
  final String? url;
  final String? imagePath;
  final double iconSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final placeholder = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Center(
        child: Icon(Icons.restaurant_menu, size: iconSize, color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    );
    final path = imagePath;
    if (path != null && path.isNotEmpty) {
      return Image.file(
        ref.watch(imageStoreProvider).file(path),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => placeholder,
      );
    }
    final u = url;
    if (u == null || u.isEmpty) return placeholder;
    return Image.network(u, fit: BoxFit.cover, errorBuilder: (_, _, _) => placeholder);
  }
}
