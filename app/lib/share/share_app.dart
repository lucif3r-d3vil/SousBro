import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/recipe.dart';
import '../import/import_panel.dart';
import '../theme/brand.dart';

/// The share-sheet app: runs in ShareImportActivity's transparent window, so the app that
/// shared the link stays visible behind a small bottom sheet.
class ShareApp extends StatelessWidget {
  const ShareApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'SousBro',
    debugShowCheckedModeBanner: false,
    theme: BrandTheme.light,
    darkTheme: BrandTheme.dark,
    home: const _ShareSheet(),
  );
}

class _ShareSheet extends StatefulWidget {
  const _ShareSheet();

  @override
  State<_ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<_ShareSheet> {
  bool _loading = true;
  String? _url;
  int _shareCount = 0; // a new share restarts the panel
  StreamSubscription<List<SharedMediaFile>>? _sub;

  @override
  void initState() {
    super.initState();
    final sharing = ReceiveSharingIntent.instance;
    sharing.getInitialMedia().then((files) {
      _onShared(files);
      sharing.reset();
    });
    _sub = sharing.getMediaStream().listen(_onShared);
  }

  void _onShared(List<SharedMediaFile> files) {
    if (!mounted) return;
    final text = files.map((f) => [f.path, ?f.message].join(' ')).join(' ');
    setState(() {
      _loading = false;
      _url = extractFirstUrl(text);
      _shareCount++;
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  /// Ends ShareImportActivity with finish() (cleaner than popping the engine on HyperOS).
  Future<void> _close() async {
    try {
      await const MethodChannel('sousbro/share').invokeMethod<void>('finish');
    } on MissingPluginException {
      await SystemNavigator.pop();
    }
  }

  /// Opens the saved recipe in the app's editor, for users who want to check the import.
  Future<void> _reviewInApp(Recipe saved) async {
    await launchUrl(Uri.parse('sousbro://open/recipe/${saved.id}/edit'), mode: LaunchMode.externalApplication);
    await _close();
  }

  /// Hands over to the app's Settings screen (the share sheet has no settings of its own).
  Future<void> _openSettings() async {
    await launchUrl(Uri.parse('sousbro://open/settings'), mode: LaunchMode.externalApplication);
    await _close();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final Widget content;
    if (_loading) {
      content = const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()));
    } else if (_url case final url?) {
      content = ImportPanel(
        key: ValueKey(_shareCount),
        url: url,
        onClose: _close,
        onOpenSettings: _openSettings,
        successBuilder: (context, saved) => _Saved(recipe: saved, onReview: () => _reviewInApp(saved), onDone: _close),
      );
    } else {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('No link found', style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          Text('Share a recipe link (a web page, Instagram reel or YouTube video).', style: theme.textTheme.bodyLarge),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(onPressed: _close, child: const Text('Close')),
          ),
        ],
      );
    }

    return Scaffold(
      // The system dims the app behind (ShareSheetTheme), so no Flutter scrim on top of it.
      backgroundColor: Colors.transparent,
      body: Stack(
        children: [
          // Tap outside the sheet to dismiss (cancels a running import).
          Positioned.fill(
            child: GestureDetector(onTap: _close, behavior: HitTestBehavior.opaque),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Material(
              color: theme.colorScheme.surface,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
              child: SafeArea(
                top: false,
                child: Padding(padding: const EdgeInsets.fromLTRB(24, 20, 24, 20), child: content),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Saved extends StatelessWidget {
  const _Saved({required this.recipe, required this.onReview, required this.onDone});
  final Recipe recipe;
  final VoidCallback onReview;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.check_circle, color: Brand.herb),
            const SizedBox(width: 8),
            Text('Saved ✓', style: theme.textTheme.titleLarge),
          ],
        ),
        const SizedBox(height: 8),
        Text(recipe.title, style: theme.textTheme.bodyLarge, maxLines: 2, overflow: TextOverflow.ellipsis),
        if (recipe.needsCheck) ...[
          const SizedBox(height: 4),
          Text('Read by AI: tap Review to check the quantities.', style: theme.textTheme.bodySmall),
        ],
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(onPressed: onDone, child: const Text('Done')),
            const SizedBox(width: 8),
            FilledButton(onPressed: onReview, child: const Text('Review')),
          ],
        ),
      ],
    );
  }
}
