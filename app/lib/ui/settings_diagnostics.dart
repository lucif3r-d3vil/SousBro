import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../discover/discover_providers.dart';
import '../discover/discover_service.dart';
import 'discover/discover_details.dart';

/// Settings > Diagnostics: runs one Discover search on this phone and shows everything that
/// happened, to copy into a bug report. Nothing is cached and the rate limit doesn't apply.
class DiagnosticsScreen extends ConsumerStatefulWidget {
  const DiagnosticsScreen({super.key});

  @override
  ConsumerState<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends ConsumerState<DiagnosticsScreen> {
  late final DiscoverService _service = ref.read(discoverServiceProvider);
  bool _running = false;
  String? _stage;
  DiscoverRefresh? _result;

  @override
  void dispose() {
    if (_running) _service.cancel();
    super.dispose();
  }

  Future<void> _test() async {
    setState(() {
      _running = true;
      _result = null;
      _stage = null;
    });
    final r = await _service.diagnose(
      onStage: (s) {
        if (mounted) setState(() => _stage = s);
      },
    );
    if (!mounted) return;
    setState(() {
      _running = false;
      _result = r;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = _result;
    return Scaffold(
      appBar: AppBar(title: const Text('Diagnostics')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Text('Test Discover search', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Runs one YouTube search ("paneer recipe") with the video engine, the way Discover does, '
            'and shows every step with its timing. Copy it to report a problem.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const Key('diagnostics-discover'),
            onPressed: _running ? null : _test,
            icon: _running
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.play_arrow),
            label: Text(_running ? (_stage ?? 'Running…') : 'Test Discover search'),
          ),
          if (r != null) ...[
            const SizedBox(height: 16),
            Text(
              r.status == DiscoverStatus.ok
                  ? 'Search works: ${r.cache.videos.length} videos found.'
                  : discoverStatusText(r, hasVideos: false) ?? r.status.name,
              key: const Key('diagnostics-result'),
              style: theme.textTheme.bodyLarge,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  icon: const Icon(Icons.copy),
                  label: const Text('Copy details'),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: r.details));
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Details copied')));
                  },
                ),
                if (offersEngineUpdate(r)) const UpdateEngineButton(),
              ],
            ),
            const SizedBox(height: 8),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SelectableText(
                  r.details,
                  key: const Key('diagnostics-details'),
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
