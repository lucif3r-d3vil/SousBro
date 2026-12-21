import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../import/llm/client.dart';
import '../import/llm/model_catalog.dart';
import '../providers.dart';
import 'settings_appearance.dart';
import 'settings_backup.dart';
import 'settings_fallbacks.dart';
import 'settings_nutrition.dart';
import 'settings_ocr.dart';
import 'settings_translate.dart';
import '../import/video/video_bridge.dart';
import '../settings/ai_settings.dart';
import '../theme/brand.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

enum _Test { idle, running, ok, failed }

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late AiProvider _provider;
  final _baseUrl = TextEditingController();
  final _model = TextEditingController();
  final _key = TextEditingController();
  bool _showKey = false;
  bool _loadingKey = true;
  _Test _test = _Test.idle;
  String? _message;
  String? _baseUrlError;
  String? _modelError;

  @override
  void initState() {
    super.initState();
    _apply(ref.read(aiSettingsStoreProvider).load());
    _refresh();
  }

  /// Settings may have been written by another engine (the import worker): show what's on disk.
  Future<void> _refresh() async {
    final s = await ref.read(aiSettingsStoreProvider).loadFresh();
    if (mounted) setState(() => _apply(s));
  }

  /// Switches the form to another provider: its stored model/base URL and its own key.
  Future<void> _switchTo(AiProvider provider) async {
    final s = await ref.read(aiSettingsStoreProvider).loadFresh(provider);
    if (mounted) setState(() => _apply(s));
  }

  void _apply(AiSettings s) {
    _provider = s.provider;
    _baseUrl.text = s.baseUrl;
    _model.text = s.model;
    _key.clear();
    _loadingKey = true;
    _test = _Test.idle;
    _baseUrlError = null;
    _modelError = null;
    _loadKey(s.provider);
  }

  Future<void> _loadKey(AiProvider provider) async {
    final key = await ref.read(apiKeyStoreProvider).read(provider);
    if (!mounted || provider != _provider) return;
    setState(() {
      _key.text = key ?? '';
      _loadingKey = false;
    });
  }

  @override
  void dispose() {
    _baseUrl.dispose();
    _model.dispose();
    _key.dispose();
    super.dispose();
  }

  AiSettings get _form => AiSettings(
    provider: _provider,
    baseUrl: _provider.baseUrl ?? normalizeBaseUrl(_baseUrl.text),
    model: _model.text.trim(),
  );

  /// Validates and stores provider, model, base URL and key. Returns false if something's missing.
  Future<bool> _save({bool quiet = false}) async {
    final s = _form;
    final baseErr = _provider.baseUrl == null ? validateBaseUrl(s.baseUrl) : null;
    final modelErr = s.model.isEmpty ? 'Enter a model name.' : null;
    setState(() {
      _baseUrlError = baseErr;
      _modelError = modelErr;
    });
    if (baseErr != null || modelErr != null) return false;
    await ref.read(aiSettingsStoreProvider).save(s);
    await ref.read(apiKeyStoreProvider).write(_provider, _key.text);
    if (!quiet && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('AI settings saved')));
    }
    return true;
  }

  Future<void> _testKey() async {
    if (_key.text.trim().isEmpty) {
      setState(() {
        _test = _Test.failed;
        _message = 'Enter an API key first.';
      });
      return;
    }
    if (!await _save(quiet: true)) return;
    setState(() => _test = _Test.running);
    final error = await testAiProvider(ref.read(settingsDioProvider), baseUrl: _form.baseUrl, apiKey: _key.text.trim());
    var message = error ?? 'It works. Recipes without structured data will be read by ${_provider.label}.';
    if (error == null && _provider == AiProvider.gemini) {
      // Which fallback models does this key have? Only those are offered and used.
      final store = ref.read(aiSettingsStoreProvider);
      try {
        final available = await fetchGeminiModels(ref.read(settingsDioProvider), _key.text.trim());
        await store.setGeminiAvailableModels(available);
        final missing = store.geminiFallbackModels.where((m) => !available.contains(m)).toList();
        message += missing.isEmpty
            ? ' All fallback models are available for this key.'
            : ' Not available for this key, so skipped: ${missing.join(', ')}.';
      } on LlmError catch (e) {
        message += " Couldn't check the fallback models (${e.message}).";
      }
    }
    if (!mounted) return;
    setState(() {
      _test = error == null ? _Test.ok : _Test.failed;
      _message = message;
    });
  }

  void _resetTest() {
    if (_test != _Test.idle) setState(() => _test = _Test.idle);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const AppearanceSettingsSection(),
          const Divider(height: 48),
          Text('AI provider', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Pages with recipe data import without AI. For other pages and for videos, '
            'SousBro uses your own API key. A free Gemini key is enough.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          SegmentedButton<AiProvider>(
            segments: [for (final p in AiProvider.values) ButtonSegment(value: p, label: Text(p.label))],
            selected: {_provider},
            onSelectionChanged: (sel) => _switchTo(sel.first),
          ),
          const SizedBox(height: 16),
          if (_provider.baseUrl == null) ...[
            TextField(
              controller: _baseUrl,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Base URL',
                hintText: 'https://api.example.com/v1',
                errorText: _baseUrlError,
              ),
              onChanged: (_) => _resetTest(),
            ),
            const SizedBox(height: 12),
          ] else ...[
            Text('Base URL', style: theme.textTheme.labelMedium),
            const SizedBox(height: 2),
            SelectableText(_provider.baseUrl!, style: theme.textTheme.bodySmall),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _model,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: 'Model',
              helperText: _provider.modelHint,
              helperMaxLines: 2,
              errorText: _modelError,
            ),
            onChanged: (_) => _resetTest(),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _key,
            enabled: !_loadingKey,
            obscureText: !_showKey,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            decoration: InputDecoration(
              labelText: 'API key',
              helperText: 'Stored encrypted on this device, sent only to ${_provider.label}.',
              suffixIcon: IconButton(
                tooltip: _showKey ? 'Hide key' : 'Show key',
                icon: Icon(_showKey ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _showKey = !_showKey),
              ),
            ),
            onChanged: (_) => _resetTest(),
          ),
          if (_provider == AiProvider.gemini)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: () => launchUrl(Uri.parse(freeKeyUrl), mode: LaunchMode.externalApplication),
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('Get a free key at aistudio.google.com'),
              ),
            ),
          const SizedBox(height: 12),
          Row(
            children: [
              FilledButton(onPressed: _save, child: const Text('Save')),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                onPressed: _test == _Test.running ? null : _testKey,
                icon: _test == _Test.running
                    ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.wifi_tethering),
                label: const Text('Test'),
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
          const SizedBox(height: 16),
          Text(
            'Video imports may send the video\'s audio or link to your AI provider (Google for Gemini) '
            'to read the recipe.',
            style: theme.textTheme.bodySmall,
          ),
          const Divider(height: 48),
          const FallbackSettingsSection(),
          const Divider(height: 48),
          const TranslationSettingsSection(),
          const Divider(height: 48),
          const OcrSettingsSection(),
          const Divider(height: 48),
          const _VideoEngineSection(),
          const Divider(height: 48),
          Text('Reliable imports', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            "On Xiaomi/HyperOS and some other phones, set SousBro's battery usage to 'No restrictions' "
            "so imports aren't cut off.",
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => ref.read(backgroundImportProvider).openAppSettings(),
            icon: const Icon(Icons.battery_saver_outlined, size: 18),
            label: const Text('Open app settings'),
          ),
          const Divider(height: 48),
          const NutritionSettings(),
          const Divider(height: 48),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.tune),
            title: const Text('Preferences'),
            subtitle: const Text('Your diet and anything to avoid, for Ask Bro'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/settings/preferences'),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.backup_outlined),
            title: const Text('Backup & restore'),
            subtitle: const LastBackupText(),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/settings/backup'),
          ),
          if (ref.watch(updaterProvider) != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.system_update_outlined),
              title: const Text('App updates'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push('/settings/updates'),
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.bug_report_outlined),
            title: const Text('Diagnostics'),
            subtitle: const Text('Test Discover search, with full details to copy'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/settings/diagnostics'),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Open-source licenses'),
            subtitle: const Text('Nutrition data: USDA FoodData Central (public domain)'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showLicensePage(context: context, applicationName: 'SousBro'),
          ),
        ],
      ),
    );
  }
}

/// yt-dlp updates: the auto-update toggle and a manual "Update video engine" button.
class _VideoEngineSection extends ConsumerStatefulWidget {
  const _VideoEngineSection();

  @override
  ConsumerState<_VideoEngineSection> createState() => _VideoEngineSectionState();
}

class _VideoEngineSectionState extends ConsumerState<_VideoEngineSection> {
  late bool _auto = ref.read(videoEngineSettingsProvider).autoUpdate;
  bool _updating = false;
  String? _status;

  Future<void> _update() async {
    setState(() {
      _updating = true;
      _status = 'Updating… (the first time also prepares the engine)';
    });
    String status;
    try {
      final r = await ref.read(videoEngineProvider).updateNow();
      final v = r.version == null ? '' : ' (yt-dlp ${r.version})';
      status = r.updated ? 'Updated$v.' : 'Already up to date$v.';
    } on VideoBridgeError {
      status = "Couldn't update. Check your connection and try again.";
    } on Object {
      status = "Couldn't update the video engine.";
    }
    if (!mounted) return;
    setState(() {
      _updating = false;
      _status = status;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Video engine', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'Video links are read with yt-dlp, which needs updates when sites change. '
          'Updates download from github.com.',
          style: theme.textTheme.bodySmall,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Auto-update video engine'),
          subtitle: const Text('Checks once a week, when you import a video'),
          value: _auto,
          onChanged: (on) {
            setState(() => _auto = on);
            ref.read(videoEngineSettingsProvider).setAutoUpdate(on);
          },
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Update video engine'),
          subtitle: _status == null ? null : Text(_status!),
          trailing: _updating
              ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.system_update_alt),
          onTap: _updating ? null : _update,
        ),
      ],
    );
  }
}
