import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../cook/cook_timers.dart';
import '../../cook/timer_parse.dart';

/// The running cook timers, pinned to the bottom of cook mode and the recipe page.
class TimerBar extends ConsumerStatefulWidget {
  const TimerBar({super.key, this.recipeId});

  /// Timers of other recipes also show their recipe's title.
  final String? recipeId;

  @override
  ConsumerState<TimerBar> createState() => _TimerBarState();
}

class _TimerBarState extends ConsumerState<TimerBar> {
  Timer? _tick;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _ticking(bool on) {
    if (on && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) => mounted ? setState(() {}) : null);
    } else if (!on) {
      _tick?.cancel();
      _tick = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final timers = ref.watch(cookTimersProvider);
    _ticking(timers.any((t) => !t.paused));
    if (timers.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final now = ref.read(clockProvider)();
    final controller = ref.read(cookTimersProvider.notifier);
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      elevation: 3,
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 200),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 4),
            children: [
              for (final t in timers)
                ListTile(
                  key: ValueKey('timer-${t.id}'),
                  dense: true,
                  leading: Icon(t.paused ? Icons.pause_circle_outline : Icons.timer_outlined),
                  title: Text(
                    formatClock(t.leftAt(now)),
                    style: theme.textTheme.titleLarge?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                  subtitle: Text(
                    [t.label, 'Step ${t.step + 1}', if (t.recipeId != widget.recipeId) t.recipeTitle].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: Icon(t.paused ? Icons.play_arrow : Icons.pause),
                        tooltip: t.paused ? 'Resume timer' : 'Pause timer',
                        onPressed: () => t.paused ? controller.resume(t.id) : controller.pause(t.id),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        tooltip: 'Cancel timer',
                        onPressed: () => controller.cancel(t.id),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
