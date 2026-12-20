import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:uuid/uuid.dart';

import '../providers.dart';
import '../settings/ai_settings.dart';
import 'background_import.dart';
import 'import_service.dart';

/// First http(s) URL in shared text ("Check out this reel! https://..."), or null.
String? extractFirstUrl(String text) {
  final match = RegExp(r'https?://[^\s<>"]+', caseSensitive: false).firstMatch(text);
  return match?.group(0)?.replaceFirst(RegExp(r'[.,;:!?)\]]+$'), '');
}

/// Whether a failed import is worth trying again as is.
bool isRetryable(ImportFailure kind) => switch (kind) {
  ImportFailure.invalidUrl ||
  ImportFailure.notHtml ||
  ImportFailure.tooLarge ||
  ImportFailure.noRecipe ||
  ImportFailure.videoTooLong => false,
  _ => true, // includes needsAiKey: try again after adding a key
};

/// The app's paste flow: queues [url] in the import service (the same one the share sheet uses)
/// and shows its progress. When it ends, [onResult] gets the inbox id: the result screen
/// (`/import/<id>`) then shows the review editor or the error. Switching apps doesn't stop the
/// import; closing this panel or Cancel does.
class ImportPanel extends ConsumerStatefulWidget {
  const ImportPanel({super.key, required this.url, required this.onClose, required this.onResult});

  final String url;
  final VoidCallback onClose;
  final void Function(String importId) onResult;

  @override
  ConsumerState<ImportPanel> createState() => _ImportPanelState();
}

class _ImportPanelState extends ConsumerState<ImportPanel> {
  final String _id = const Uuid().v4();
  StreamSubscription<ImportEvent>? _sub;
  String _stage = 'Starting…';
  bool _done = false;
  bool _couldNotStart = false;

  late final BackgroundImport _background; // kept: ref can't be used in dispose()

  @override
  void initState() {
    super.initState();
    _background = ref.read(backgroundImportProvider);
    _sub = _background.events.where((e) => e.id == _id).listen(_onEvent);
    unawaited(_start());
  }

  Future<void> _start() async {
    final ok = await _background.enqueue(_id, widget.url);
    if (!ok && mounted && !_done) setState(() => _couldNotStart = true);
  }

  void _onEvent(ImportEvent e) {
    if (!mounted || _done) return;
    switch (e.type) {
      case 'progress':
        setState(() => _stage = e.text?.isNotEmpty == true ? e.text! : _stage);
      case 'cancelled':
        _done = true;
        widget.onClose();
      default: // ok | failed: the result screen shows the review editor or the error
        _done = true;
        widget.onResult(_id);
    }
  }

  void _cancel() {
    _done = true;
    unawaited(_background.cancel(_id));
    widget.onClose();
  }

  @override
  void dispose() {
    _sub?.cancel();
    if (!_done) unawaited(_background.cancel(_id)); // closing the sheet cancels
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final host = Uri.tryParse(widget.url)?.host.replaceFirst('www.', '') ?? widget.url;
    if (_couldNotStart) {
      return ImportFailureView(
        message: "SousBro couldn't start the import service. Please try again.",
        onClose: widget.onClose,
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Importing recipe…', style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(host, style: theme.textTheme.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 16),
        const LinearProgressIndicator(),
        const SizedBox(height: 8),
        Text(_stage, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 4),
        Text("You can switch apps: you'll get a notification when it's ready.", style: theme.textTheme.bodySmall),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerRight,
          child: OutlinedButton(onPressed: _cancel, child: const Text('Cancel')),
        ),
      ],
    );
  }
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
    this.extra,
  });
  final String message;

  /// Shown under the message (e.g. the offer to download the on-screen text reader).
  final Widget? extra;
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
        if (widget.extra case final extra?) ...[const SizedBox(height: 12), extra],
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
              constraints: const BoxConstraints(maxHeight: 280),
              child: Scrollbar(
                thumbVisibility: true,
                child: SingleChildScrollView(child: SelectableText(detail, style: theme.textTheme.bodySmall)),
              ),
            ),
          if (_showDetail)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: detail));
                  if (context.mounted) {
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Details copied')));
                  }
                },
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('Copy details'),
              ),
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
