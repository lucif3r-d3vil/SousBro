import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';

/// A recipe's picture: the user's own photo ([imagePath], a file in app storage) when set,
/// else the source's [url]. When there's neither, it fails, or we're offline: [RecipeArt].
class RecipeImage extends ConsumerWidget {
  const RecipeImage({super.key, required this.url, this.imagePath, this.iconSize = 32, this.emoji});
  final String? url;
  final String? imagePath;
  final double iconSize;

  /// The dish's main ingredient, for the placeholder art.
  final String? emoji;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final placeholder = RecipeArt(emoji: emoji, size: iconSize);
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

/// Placeholder art: an accent-tinted dot pattern with the dish's main ingredient emoji (or a
/// plate icon when we don't know one).
class RecipeArt extends StatelessWidget {
  const RecipeArt({super.key, this.emoji, this.size = 32});
  final String? emoji;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [scheme.primaryContainer, Color.lerp(scheme.primaryContainer, scheme.primary, 0.35)!],
        ),
      ),
      child: CustomPaint(
        painter: _DotsPainter(scheme.onPrimaryContainer.withValues(alpha: 0.10)),
        child: Center(
          child: ExcludeSemantics(
            child: emoji == null
                ? Icon(Icons.restaurant_menu, size: size, color: scheme.onPrimaryContainer)
                : Text(emoji!, style: TextStyle(fontSize: size * 1.1, height: 1)),
          ),
        ),
      ),
    );
  }
}

class _DotsPainter extends CustomPainter {
  _DotsPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    const gap = 18.0;
    for (var y = 0.0, row = 0; y < size.height + gap; y += gap, row++) {
      for (var x = row.isEven ? 0.0 : gap / 2; x < size.width + gap; x += gap) {
        canvas.drawCircle(Offset(x, y), 2.2, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DotsPainter old) => old.color != color;
}
