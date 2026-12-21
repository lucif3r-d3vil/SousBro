import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../providers.dart';

/// Bottom navigation: Recipes, Plan, Groceries. Each tab keeps its own state.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key, required this.shell});
  final StatefulNavigationShell shell;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  StatefulNavigationShell get shell => widget.shell;

  @override
  void initState() {
    super.initState();
    _checkForUpdate();
  }

  /// On app start, at most once a day, only when "Check for updates automatically" is on.
  Future<void> _checkForUpdate() async {
    final updater = ref.read(updaterProvider);
    if (updater == null) return;
    try {
      final release = (await updater.autoCheckIfDue())?.release;
      if (release == null || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('SousBro ${release.version} is available.'),
          duration: const Duration(seconds: 8),
          action: SnackBarAction(
            label: 'View',
            onPressed: () => context.push('/settings/updates', extra: release),
          ),
        ),
      );
    } catch (_) {
      // Offline or GitHub unreachable: try again on a later start.
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: shell,
    bottomNavigationBar: NavigationBar(
      selectedIndex: shell.currentIndex,
      onDestinationSelected: (i) => shell.goBranch(i, initialLocation: i == shell.currentIndex),
      destinations: const [
        NavigationDestination(
          icon: Icon(Icons.menu_book_outlined),
          selectedIcon: Icon(Icons.menu_book),
          label: 'Recipes',
        ),
        NavigationDestination(
          icon: Icon(Icons.calendar_view_week_outlined),
          selectedIcon: Icon(Icons.calendar_view_week),
          label: 'Plan',
        ),
        NavigationDestination(
          icon: Icon(Icons.shopping_basket_outlined),
          selectedIcon: Icon(Icons.shopping_basket),
          label: 'Groceries',
        ),
      ],
    ),
  );
}
