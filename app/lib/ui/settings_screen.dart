import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import '../theme/brand.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

enum _Test { idle, running, ok, failed }

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final _controller = TextEditingController(text: ref.read(serverUrlProvider));
  _Test _test = _Test.idle;
  String? _message;
  String? _urlError;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Validates and stores the URL. Returns false if it's not a usable http(s) URL.
  Future<bool> _save() async {
    final uri = Uri.tryParse(_controller.text.trim());
    final ok = uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty;
    setState(() => _urlError = ok ? null : 'Enter a URL like http://localhost:8000');
    if (ok) await ref.read(serverUrlProvider.notifier).set(_controller.text);
    return ok;
  }

  Future<void> _testConnection() async {
    if (!await _save()) return;
    setState(() => _test = _Test.running);
    final error = await ref.read(importClientProvider).checkHealth();
    if (!mounted) return;
    setState(() {
      _test = error == null ? _Test.ok : _Test.failed;
      _message = error ?? 'Connected. Your server is ready to import.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Import server', style: theme.textTheme.titleMedium),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(labelText: 'Server URL', errorText: _urlError),
            onSubmitted: (_) => _save(),
            onChanged: (_) => setState(() => _test = _Test.idle),
          ),
          const SizedBox(height: 8),
          Text(
            'Over USB, run "adb reverse tcp:8000 tcp:8000" on your computer and keep '
            'http://localhost:8000. Servers on other hosts need https:// in release builds.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              FilledButton.icon(
                onPressed: _test == _Test.running ? null : _testConnection,
                icon: _test == _Test.running
                    ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.wifi_tethering),
                label: const Text('Test connection'),
              ),
            ],
          ),
          if (_test == _Test.ok || _test == _Test.failed) ...[
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  _test == _Test.ok ? Icons.check_circle : Icons.error_outline,
                  color: _test == _Test.ok ? Brand.herb : theme.colorScheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(child: Text(_message ?? '', style: theme.textTheme.bodyMedium)),
              ],
            ),
          ],
          const Divider(height: 48),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Open-source licenses'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showLicensePage(context: context, applicationName: 'SousBro'),
          ),
        ],
      ),
    );
  }
}
