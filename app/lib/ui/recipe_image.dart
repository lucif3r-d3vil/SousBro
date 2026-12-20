import 'package:flutter/material.dart';

/// Network image with a quiet placeholder when there's no URL, it fails, or we're offline.
class RecipeImage extends StatelessWidget {
  const RecipeImage({super.key, required this.url, this.iconSize = 32});
  final String? url;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final placeholder = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Center(
        child: Icon(Icons.restaurant_menu, size: iconSize, color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    );
    final u = url;
    if (u == null || u.isEmpty) return placeholder;
    return Image.network(u, fit: BoxFit.cover, errorBuilder: (_, _, _) => placeholder);
  }
}
