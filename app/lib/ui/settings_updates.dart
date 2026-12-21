import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import '../update/releases.dart';
import '../update/updater.dart';
import 'settings_backup.dart' show formatWhen;

/// Settings > App updates: automatic check, Check now, release notes, download and install.
class UpdatesScreen extends ConsumerStatefulWidget {
  const UpdatesScreen({super.key, this.release});

  /// A release found by the check on app start.
  final Release? release;

  @override
  ConsumerState<UpdatesScreen> createState() => _UpdatesScreenState();
}

enum _Phase { idle, checking, downloading, ready, needsPermission }

class _UpdatesScreenState extends ConsumerState<UpdatesScreen> with WidgetsBindingObserver {
  _Phase _phase = _Phase.idle;
  UpdateCheck? _check;
  String? _installed;
  String? _error;
  double? _progress;
  File? _apk;

  Updater get _u => ref.read(updaterProvider)!;
  Release? get _release => _check?.release ?? widget.release;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _u.platform.info().then((i) {
      if (mounted) setState(() => _installed = i.version);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back from "Install unknown apps": try again if it's allowed now.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _phase == _Phase.needsPermission && _apk != null) _install();
  }

  Future<void> _checkNow() async {
    setState(() {
      _phase = _Phase.checking;
      _error = null;
    });
    try {
      final c = await _u.checkNow();
      if (mounted) setState(() => _check = c);
    } on UpdateException catch (e) {
      _error = e.message;
    } catch (_) {
      _error = "Couldn't reach GitHub. Check your connection and try again.";
    }
    if (mounted) setState(() => _phase = _Phase.idle);
  }

  Future<void> _download() async {
    setState(() {
      _phase = _Phase.downloading;
      _progress = null;
      _error = null;
    });
    try {
      _apk = await _u.download(
        _release!,
        onProgress: (got, total) {
          if (mounted && total > 0) setState(() => _progress = got / total);
        },
      );
      await _install();
    } on UpdateException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _phase = _Phase.idle;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'The download failed. Try again.';
        _phase = _Phase.idle;
      });
    }
  }

  Future<void> _install() async {
    try {
      await _u.install(_apk!);
      if (mounted) setState(() => _phase = _Phase.ready);
    } on InstallNotAllowed {
      if (mounted) setState(() => _phase = _Phase.needsPermission);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = "Android couldn't start the install.";
        _phase = _Phase.ready;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = _release;
    final busy = _phase == _Phase.checking || _phase == _Phase.downloading;
    return Scaffold(
      appBar: AppBar(title: const Text('App updates')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Text('Installed: SousBro ${_installed ?? '…'}', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Updates come from SousBro\'s GitHub Releases (api.github.com, github.com). Each download is '
            'checked against its SHA-256 and must be signed with the same key as this app. Android '
            'always asks you to confirm the install.',
            style: theme.textTheme.bodySmall,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Check for updates automatically'),
            subtitle: const Text('At most once a day, when the app opens'),
            value: _u.autoCheck,
            onChanged: (on) async {
              await _u.setAutoCheck(on);
              if (mounted) setState(() {});
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Check now'),
            subtitle: Text(
              _check != null && r == null
                  ? 'SousBro is up to date.'
                  : _u.lastCheck == null
                  ? 'Never checked'
                  : 'Last checked ${formatWhen(_u.lastCheck!)}',
            ),
            trailing: _phase == _Phase.checking
                ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
            onTap: busy ? null : _checkNow,
          ),
          if (_error case final e?)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(e, style: TextStyle(color: theme.colorScheme.error)),
            ),
          if (r != null) ...[
            const Divider(height: 32),
            Text('${r.name}${r.prerelease ? ' (pre-release)' : ''}', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            if (r.notes.trim().isNotEmpty) SelectableText(r.notes.trim(), style: theme.textTheme.bodyMedium),
            const SizedBox(height: 16),
            if (_phase == _Phase.downloading) ...[
              LinearProgressIndicator(value: _progress),
              const SizedBox(height: 8),
              Text(_progress == null ? 'Downloading…' : 'Downloading… ${(_progress! * 100).round()}%'),
            ] else if (_phase == _Phase.needsPermission) ...[
              const Text('To install updates, allow SousBro to install apps, then come back.'),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: () => _u.platform.openInstallSettings(),
                icon: const Icon(Icons.settings_outlined, size: 18),
                label: const Text('Allow installs from SousBro'),
              ),
            ] else if (_phase == _Phase.ready)
              OutlinedButton.icon(
                onPressed: _install,
                icon: const Icon(Icons.install_mobile, size: 18),
                label: const Text('Install again'),
              )
            else
              FilledButton.icon(
                onPressed: busy ? null : _download,
                icon: const Icon(Icons.system_update, size: 18),
                label: Text('Download and install ${r.version}'),
              ),
          ],
        ],
      ),
    );
  }
}
