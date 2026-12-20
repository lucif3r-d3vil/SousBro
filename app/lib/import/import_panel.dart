import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/recipe.dart';
import '../providers.dart';
import '../settings/ai_settings.dart';
import 'import_service.dart';

/// First http(s) URL in shared text ("Check out this reel! https://..."), or null.
String? extractFirstUrl(String text) {
  final match = RegExp(r'https?://[^\s<>"]+', caseSensitive: false).firstMatch(text);
  return match?.group(0)?.replaceFirst(RegExp(r'[.,;:!?)\]]+$'), '');
}

/// Runs one import and shows its progress. On success the recipe is saved to the device DB if
/// [saveOnSuccess] (the share sheet's quick flow), then [successBuilder] decides what to show.
/// The app passes `saveOnSuccess: false` and opens the review screen, which saves.
class ImportPanel extends ConsumerStatefulWidget {
  const ImportPanel({
    super.key,
    required this.url,
    required this.onClose,
    required this.successBuilder,
    required this.onOpenSettings,
    this.saveOnSuccess = true,
  });

  final String url;
  final VoidCallback onClose;
  final bool saveOnSuccess;

  /// Opens the AI settings (the share sheet hands over to the app for this).
  final VoidCallback onOpenSettings;
  final Widget Function(BuildContext context, Recipe saved) successBuilder;

  @override
  ConsumerState<ImportPanel> createState() => _ImportPanelState();
}

class _ImportPanelState extends ConsumerState<ImportPanel> {
  ImportRun? _run;
  StreamSubscription<ImportState>? _sub;
  ImportState _state = const ImportStarting();
  Recipe? _saved;
  String? _saveError;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    _sub?.cancel();
    final run = ref.read(importServiceProvider).start(widget.url);
    _run = run;
    setState(() {
      _state = run.current;
      _saved = null;
      _saveError = null;
    });
    _sub = run.states.listen(_onState);
  }

  Future<void> _onState(ImportState s) async {
    if (!mounted) return;
    setState(() => _state = s);
    switch (s) {
      case ImportSucceeded(:final recipe):
        if (!widget.saveOnSuccess) {
          setState(() => _saved = recipe);
          return;
        }
        try {
          await ref.read(databaseProvider).saveRecipe(recipe);
          if (mounted) setState(() => _saved = recipe);
        } on Object catch (e) {
          if (mounted) setState(() => _saveError = '$e');
        }
      case ImportCancelled():
        widget.onClose();
      default:
        break;
    }
  }

  @override
  void dispose() {
    _run?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final host = Uri.tryParse(widget.url)?.host.replaceFirst('www.', '') ?? widget.url;

    if (_saved case final saved?) return widget.successBuilder(context, saved);
    if (_saveError != null) {
      return ImportFailureView(
        message: "The recipe was imported but couldn't be saved on this device.",
        detail: _saveError,
        onClose: widget.onClose,
        onRetry: _start,
      );
    }

    return switch (_state) {
      ImportFailed(:final kind, :final message, :final detail) => ImportFailureView(
        message: message,
        detail: detail,
        onClose: widget.onClose,
        onRetry: _retryable(kind) ? _start : null,
        needsAiKey: kind == ImportFailure.needsAiKey || kind == ImportFailure.videoNeedsGemini,
        onOpenSettings: widget.onOpenSettings,
      ),
      _ => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Importing recipe…', style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(host, style: theme.textTheme.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 16),
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(_stageText(_state), style: theme.textTheme.bodyMedium),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton(onPressed: () => _run?.cancel(), child: const Text('Cancel')),
          ),
        ],
      ),
    };
  }

  static bool _retryable(ImportFailure kind) => switch (kind) {
    ImportFailure.invalidUrl ||
    ImportFailure.notHtml ||
    ImportFailure.tooLarge ||
    ImportFailure.noRecipe ||
    ImportFailure.videoTooLong => false,
    _ => true, // includes needsAiKey: try again after adding a key
  };

  static String _stageText(ImportState s) => switch (s) {
    ImportInProgress(stage: final p?) when p.isNotEmpty => '${p[0].toUpperCase()}${p.substring(1)}…',
    _ => 'Starting…',
  };
}

/// A failed import: friendly message, plus the technical detail behind a small "Details" toggle.
/// [needsAiKey] adds a link to get a free key and a button to open Settings.
class ImportFailureView extends StatefulWidget {
  const ImportFailureView({
    super.key,
    required this.message,
    this.detail,
    required this.onClose,
    this.onRetry,
    this.needsAiKey = false,
    this.onOpenSettings,
  });
  final String message;
  final String? detail;
  final VoidCallback onClose;
  final VoidCallback? onRetry;
  final bool needsAiKey;
  final VoidCallback? onOpenSettings;

  @override
  State<ImportFailureView> createState() => _ImportFailureViewState();
}

class _ImportFailureViewState extends State<ImportFailureView> {
  bool _showDetail = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final detail = widget.detail?.trim();
    final hasDetail = detail != null && detail.isNotEmpty;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.error_outline, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Text("Couldn't import", style: theme.textTheme.titleLarge),
          ],
        ),
        const SizedBox(height: 12),
        Text(widget.message, style: theme.textTheme.bodyLarge),
        if (widget.needsAiKey) ...[
          const SizedBox(height: 4),
          TextButton.icon(
            onPressed: () => launchUrl(Uri.parse(freeKeyUrl), mode: LaunchMode.externalApplication),
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            icon: const Icon(Icons.open_in_new, size: 18),
            label: const Text('Get a free key at aistudio.google.com'),
          ),
        ],
        if (hasDetail) ...[
          const SizedBox(height: 4),
          TextButton.icon(
            onPressed: () => setState(() => _showDetail = !_showDetail),
            style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
            icon: Icon(_showDetail ? Icons.expand_less : Icons.expand_more, size: 18),
            label: const Text('Details'),
          ),
          if (_showDetail)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              constraints: const BoxConstraints(maxHeight: 160),
              child: SingleChildScrollView(child: SelectableText(detail, style: theme.textTheme.bodySmall)),
            ),
        ],
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(onPressed: widget.onClose, child: const Text('Close')),
            if (widget.needsAiKey && widget.onOpenSettings != null) ...[
              const SizedBox(width: 8),
              OutlinedButton(onPressed: widget.onOpenSettings, child: const Text('Settings')),
            ],
            if (widget.onRetry != null) ...[
              const SizedBox(width: 8),
              FilledButton(onPressed: widget.onRetry, child: const Text('Try again')),
            ],
          ],
        ),
      ],
    );
  }
}
