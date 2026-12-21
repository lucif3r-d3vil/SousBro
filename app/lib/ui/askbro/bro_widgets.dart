import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../theme/brand.dart';

/// Bro's avatar: the Buddy Toque mark, as is.
class BroAvatar extends StatelessWidget {
  const BroAvatar({super.key, this.size = 32});
  final double size;

  @override
  Widget build(BuildContext context) =>
      SvgPicture.asset(Brand.markAsset, width: size, height: size, semanticsLabel: 'Bro');
}

/// A chat bubble from Bro (left, with the mark).
class BroBubble extends StatelessWidget {
  const BroBubble(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, right: 48),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          const BroAvatar(),
          const SizedBox(width: 8),
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(16),
                  topRight: Radius.circular(16),
                  bottomRight: Radius.circular(16),
                  bottomLeft: Radius.circular(4),
                ),
              ),
              child: Text(text, style: theme.textTheme.bodyLarge),
            ),
          ),
        ],
      ),
    );
  }
}

/// The user's answer (right).
class UserBubble extends StatelessWidget {
  const UserBubble(this.text, {super.key, this.skipped = false});
  final String text;
  final bool skipped;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12, left: 64),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: skipped ? theme.colorScheme.surfaceContainer : theme.colorScheme.primaryContainer,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(16),
            bottomLeft: Radius.circular(16),
            bottomRight: Radius.circular(4),
          ),
        ),
        child: Text(
          text,
          style: theme.textTheme.bodyLarge?.copyWith(
            color: skipped ? theme.colorScheme.onSurfaceVariant : theme.colorScheme.onPrimaryContainer,
            fontStyle: skipped ? FontStyle.italic : null,
          ),
        ),
      ),
    );
  }
}

/// A list of removable chips plus a field to add more (ingredients, things to avoid).
class ChipListInput extends StatefulWidget {
  const ChipListInput({super.key, required this.items, required this.onChanged, required this.hint, this.fieldKey});

  final List<String> items;
  final ValueChanged<List<String>> onChanged;
  final String hint;
  final Key? fieldKey;

  @override
  State<ChipListInput> createState() => _ChipListInputState();
}

class _ChipListInputState extends State<ChipListInput> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _add() {
    final added = _controller.text.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty);
    final have = {for (final i in widget.items) i.toLowerCase()};
    final next = [...widget.items, ...added.where((a) => have.add(a.toLowerCase()))];
    _controller.clear();
    if (next.length != widget.items.length) widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (widget.items.isNotEmpty)
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final i in widget.items)
              InputChip(label: Text(i), onDeleted: () => widget.onChanged([...widget.items]..remove(i))),
          ],
        ),
      TextField(
        key: widget.fieldKey,
        controller: _controller,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(
          hintText: widget.hint,
          suffixIcon: IconButton(icon: const Icon(Icons.add), tooltip: 'Add', onPressed: _add),
        ),
        onSubmitted: (_) => _add(),
      ),
    ],
  );
}
