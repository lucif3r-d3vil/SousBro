import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../cookbooks/cookbook_providers.dart';
import '../backup/auto_backup.dart';
import '../backup/backup_format.dart';
import '../backup/backup_service.dart';
import '../providers.dart';
import '../theme/app_theme.dart';

String formatWhen(DateTime d) {
  final l = d.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
}

/// "Last backup: …", with a warning when it's older than 14 days or never happened.
class LastBackupText extends ConsumerWidget {
  const LastBackupText({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final last = ref.watch(backupServiceProvider)?.lastBackupAt;
    final stale = backupIsStale(last, DateTime.now());
    final text = last == null ? 'No backup yet' : 'Last backup: ${formatWhen(last)}';
    final color = Theme.of(context).colorScheme.error;
    return Row(
      children: [
        if (stale) ...[Icon(Icons.warning_amber_rounded, size: 16, color: color), const SizedBox(width: 4)],
        Flexible(
          child: Text(
            stale && last != null ? '$text (over 14 days ago)' : text,
            style: stale ? TextStyle(color: color) : null,
          ),
        ),
      ],
    );
  }
}

/// Settings > Backup & restore.
class BackupScreen extends ConsumerStatefulWidget {
  const BackupScreen({super.key});

  @override
  ConsumerState<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends ConsumerState<BackupScreen> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // The backup worker writes settings from another engine.
    ref.read(sharedPrefsProvider).reload().then((_) {
      if (mounted) setState(() {});
    });
  }

  BackupService get _service => ref.read(backupServiceProvider)!;

  Future<Directory> _workDir() async {
    final d = Directory('${(await getTemporaryDirectory()).path}/backup');
    await d.create(recursive: true);
    return d;
  }

  void _say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _run(Future<void> Function() work) async {
    setState(() => _busy = true);
    try {
      await work();
    } on BackupException catch (e) {
      if (mounted) await _error(e.message);
    } catch (e) {
      if (mounted) await _error('Something went wrong: ${e.runtimeType}.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _error(String message) => showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text("Couldn't restore"),
      content: Text(message),
      actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
    ),
  );

  Future<void> _export({required bool share}) => _run(() async {
    final name = backupFileName(DateTime.now());
    final dir = await _workDir();
    // Earlier exports (kept until now so a share target could read them) aren't needed any more.
    await for (final f in dir.list()) {
      if (f is File) await f.delete();
    }
    final file = File('${dir.path}/$name');
    final counts = await _service.exportTo(file);
    final files = ref.read(filesBridgeProvider);
    if (share) {
      await files.share(file.path, name);
    } else {
      final saved = await files.saveAs(file.path, name);
      if (mounted) _say(saved ? 'Backup saved: ${counts.recipes} recipes.' : 'Not saved.');
      if (await file.exists()) await file.delete();
    }
  });

  Future<void> _restore() => _run(() async {
    final file = File('${(await _workDir()).path}/restore$backupExtension');
    if (!await ref.read(filesBridgeProvider).pick(file.path)) return;
    final opened = await _service.open(file);
    try {
      if (!mounted) return;
      final mode = await _preview(opened);
      if (mode == null || !mounted) return;
      if (mode == RestoreMode.replaceAll && !await _confirmReplace()) return;
      final r = await _service.restore(opened, mode);
      ref.invalidate(appThemeProvider);
      ref.invalidate(hiddenSmartProvider);
      final db = ref.read(databaseProvider);
      db.markTablesUpdated(db.allTables);
      if (mounted) {
        _say(
          mode == RestoreMode.replaceAll
              ? 'Restored ${r.added} recipes.'
              : 'Restored: ${r.added} new, ${r.updated} updated, ${r.kept} kept from this phone.',
        );
      }
    } finally {
      await opened.close();
      if (await file.exists()) await file.delete();
    }
  });

  Future<RestoreMode?> _preview(OpenedBackup b) {
    final c = b.counts;
    final rows = [
      ('Recipes', c.recipes),
      ('Recently deleted', c.deletedRecipes),
      ('Translations', c.translations),
      ('Meal plan entries', c.planEntries),
      ('Grocery items', c.groceryItems),
      ('Aisle choices', c.aisleOverrides),
      ('Cookbooks', c.cookbooks),
      ('Photos', c.photos),
      ('Settings', c.settings),
    ];
    return showDialog<RestoreMode>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(b.isCookbook ? 'Import this cookbook?' : 'Restore this backup?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Made on ${formatWhen(b.manifest.createdAt)} with SousBro ${b.manifest.appVersion}.'),
              const SizedBox(height: 12),
              for (final (label, n) in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(child: Text(label)),
                      Text('$n'),
                    ],
                  ),
                ),
              const SizedBox(height: 12),
              Text(
                b.isCookbook
                    ? 'A shared cookbook is only ever merged in: your recipes and settings stay; for a '
                          'recipe on both, the newer edit wins.'
                    : 'Merge keeps what is on this phone and adds the backup; for a recipe on both, the newer '
                          'edit wins. Replace all makes this phone match the backup.',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          if (!b.isCookbook)
            TextButton(onPressed: () => Navigator.pop(ctx, RestoreMode.replaceAll), child: const Text('Replace all')),
          FilledButton(onPressed: () => Navigator.pop(ctx, RestoreMode.merge), child: const Text('Merge')),
        ],
      ),
    );
  }

  Future<bool> _confirmReplace() async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Replace everything?'),
          content: const Text(
            'All recipes, meal plans, grocery items and settings on this phone are replaced by the '
            'backup. A safety backup of the current data is saved in the app first.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Replace all')),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Backup & restore')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (_busy) const LinearProgressIndicator(),
          const SizedBox(height: 8),
          const LastBackupText(),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.key_off_outlined, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Backups never include your API keys or other secrets. After restoring on a new '
                      'phone, enter your key again in Settings.',
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'One .sousbro file with all recipes (including recently deleted ones), translations, meal '
            'plan, grocery list, aisle choices, settings and recipe photos.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _busy ? null : () => _export(share: false),
                icon: const Icon(Icons.save_alt, size: 18),
                label: const Text('Save backup'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _export(share: true),
                icon: const Icon(Icons.share_outlined, size: 18),
                label: const Text('Share backup'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _restore,
                icon: const Icon(Icons.restore, size: 18),
                label: const Text('Restore from file'),
              ),
            ],
          ),
          const Divider(height: 48),
          const _AutoBackupSection(),
        ],
      ),
    );
  }
}

class _AutoBackupSection extends ConsumerStatefulWidget {
  const _AutoBackupSection();

  @override
  ConsumerState<_AutoBackupSection> createState() => _AutoBackupSectionState();
}

class _AutoBackupSectionState extends ConsumerState<_AutoBackupSection> {
  AutoBackupSettings get _s => ref.read(autoBackupSettingsProvider);

  Future<void> _reschedule() =>
      ref.read(filesBridgeProvider).schedule(_s.enabled && _s.folderUri != null ? _s.frequency.days : null);

  Future<bool> _pickFolder() async {
    final f = await ref.read(filesBridgeProvider).pickFolder();
    if (f == null) return false;
    await _s.setFolder(f.uri, f.name);
    return true;
  }

  Future<void> _toggle(bool on) async {
    if (on && _s.folderUri == null && !await _pickFolder()) return;
    await _s.setEnabled(on);
    await _reschedule();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = _s;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Automatic backup', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'Saves a backup to a folder you pick (on the phone, or a synced folder such as Drive), in the '
          'background. Older automatic backups are deleted.',
          style: theme.textTheme.bodySmall,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Back up automatically'),
          value: s.enabled,
          onChanged: _toggle,
        ),
        if (s.enabled) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Folder'),
            subtitle: Text(s.folderName ?? 'Not chosen'),
            trailing: const Icon(Icons.folder_open),
            onTap: () async {
              if (await _pickFolder()) {
                await _reschedule();
                if (mounted) setState(() {});
              }
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('How often'),
            trailing: SegmentedButton<BackupFrequency>(
              segments: [for (final f in BackupFrequency.values) ButtonSegment(value: f, label: Text(f.label))],
              selected: {s.frequency},
              onSelectionChanged: (sel) async {
                await s.setFrequency(sel.single);
                await _reschedule();
                if (mounted) setState(() {});
              },
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Keep the last'),
            trailing: DropdownButton<int>(
              value: s.keep,
              items: [
                for (final n in {1, 2, 3, 5, 7, 10, 14, 30, s.keep}.toList()..sort())
                  DropdownMenuItem(value: n, child: Text('$n')),
              ],
              onChanged: (n) async {
                if (n == null) return;
                await s.setKeep(n);
                if (mounted) setState(() {});
              },
            ),
          ),
          if (s.lastError case final err?)
            Text(err, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
        ],
      ],
    );
  }
}
