import 'package:flutter/material.dart';

import '../data/diet_mark.dart';

/// FSSAI colours: green for vegetarian, brown for non-vegetarian.
const fssaiGreen = Color(0xFF008A3E);
const fssaiBrown = Color(0xFF7A3E12);

/// The Indian food-packaging mark, drawn as a vector: a filled green circle in a green square
/// outline (veg) or a filled brown triangle in a brown square outline (non-veg). Always on a
/// white tile, as on packs, so it reads on dark themes and photos too.
class DietMarkBadge extends StatelessWidget {
  const DietMarkBadge({super.key, required this.mark, this.size = 18});
  final DietMark mark;
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: mark.label,
    image: true,
    child: ExcludeSemantics(
      child: CustomPaint(size: Size.square(size), painter: _MarkPainter(mark)),
    ),
  );
}

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.mark);
  final DietMark mark;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final color = mark == DietMark.veg ? fssaiGreen : fssaiBrown;
    final stroke = (s * 0.1).clamp(1.0, 3.0);
    final rect = Rect.fromLTWH(stroke / 2, stroke / 2, s - stroke, s - stroke);
    final r = Radius.circular(s * 0.12);
    canvas.drawRRect(RRect.fromRectAndRadius(rect, r), Paint()..color = Colors.white);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, r),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke,
    );
    final fill = Paint()..color = color;
    final c = Offset(s / 2, s / 2);
    if (mark == DietMark.veg) {
      canvas.drawCircle(c, s * 0.25, fill);
    } else {
      final h = s * 0.48, w = s * 0.52;
      final path = Path()
        ..moveTo(c.dx, c.dy - h / 2)
        ..lineTo(c.dx + w / 2, c.dy + h / 2)
        ..lineTo(c.dx - w / 2, c.dy + h / 2)
        ..close();
      canvas.drawPath(path, fill);
    }
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.mark != mark;
}
