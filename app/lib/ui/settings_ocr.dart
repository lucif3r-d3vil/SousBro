import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../import/ocr/tessdata.dart';
import '../providers.dart';

/// Asks before downloading [set] (its exact size), then downloads it with progress. Returns
/// true when it is installed. Declining or a failed download (offline, bad checksum) returns
/// false with a clear message.
Future<bool> confirmAndDownloadTessdata(BuildContext context, TessdataStore store, TessdataSet set) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(set == TessdataSet.fast ? 'Download the on-screen text reader?' : 'Download better OCR accuracy?'),
      content: Text(
        'SousBro reads on-screen text on your phone when no AI model can watch a video. '
        'This downloads ${set.sizeLabel} (${set.totalBytes} bytes) of English, Hindi and Marathi language data '
        'from github.com, once. Each file is checked against a pinned checksum.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Not now')),
        FilledButton(onPressed: () => Navigator.of(context).pop(true), child: Text('Download ${set.sizeLabel}')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return false;
  final progress = ValueNotifier<double>(0);
  final cancel = CancelToken();
  var dialogOpen = true;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: Text('Downloading ${set.sizeLabel}'),
      content: ValueListenableBuilder<double>(
        valueListenable: progress,
        builder: (_, v, _) => LinearProgressIndicator(value: v == 0 ? null : v),
      ),
      actions: [TextButton(onPressed: cancel.cancel, child: const Text('Cancel'))],
    ),
  ).whenComplete(() => dialogOpen = false);
  String? error;
  try {
    await store.download(set, cancelToken: cancel, onProgress: (done, total) => progress.value = done / total);
  } on TessdataError catch (e) {
    error = e.message;
  } on DioException {
    error = 'Download cancelled.';
  }
  if (context.mounted && dialogOpen) Navigator.of(context, rootNavigator: true).pop();
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(error ?? 'On-screen text reader ready (${set.label}).')));
  }
  return error == null;
}

/// Settings > On-screen text (OCR): what is installed, and the optional better-accuracy set.
class OcrSettingsSection extends ConsumerStatefulWidget {
  const OcrSettingsSection({super.key});

  @override
  ConsumerState<OcrSettingsSection> createState() => _OcrSettingsSectionState();
}

class _OcrSettingsSectionState extends ConsumerState<OcrSettingsSection> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final store = ref.watch(tessdataStoreProvider);
    if (store == null) return const SizedBox.shrink();
    final fast = store.installed(TessdataSet.fast);
    final best = store.installed(TessdataSet.best);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('On-screen text (OCR)', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'When no AI model can watch a video, SousBro reads its on-screen text on your phone and sends '
          'that text, with the caption, to a text model. English, Hindi and Marathi.',
          style: theme.textTheme.bodySmall,
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Standard (${TessdataSet.fast.sizeLabel})'),
          subtitle: Text(fast ? 'Downloaded' : 'Not downloaded'),
          trailing: fast
              ? TextButton(
                  onPressed: () async {
                    await store.delete(TessdataSet.fast);
                    setState(() {});
                  },
                  child: const Text('Delete'),
                )
              : OutlinedButton(
                  onPressed: () async {
                    await confirmAndDownloadTessdata(context, store, TessdataSet.fast);
                    if (mounted) setState(() {});
                  },
                  child: const Text('Download'),
                ),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Better OCR accuracy (${TessdataSet.best.sizeLabel})'),
          subtitle: Text(best ? 'Downloaded, used instead of Standard' : 'Optional, slower but more accurate'),
          trailing: best
              ? TextButton(
                  onPressed: () async {
                    await store.delete(TessdataSet.best);
                    setState(() {});
                  },
                  child: const Text('Delete'),
                )
              : OutlinedButton(
                  onPressed: () async {
                    await confirmAndDownloadTessdata(context, store, TessdataSet.best);
                    if (mounted) setState(() {});
                  },
                  child: const Text('Download'),
                ),
        ),
      ],
    );
  }
}
