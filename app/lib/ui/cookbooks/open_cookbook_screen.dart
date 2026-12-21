import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../backup/backup_format.dart';
import '../../backup/backup_service.dart';
import '../../backup/opened_files.dart';
import '../../providers.dart';
import '../settings_backup.dart' show formatWhen;

final openedFilesProvider = Provider<OpenedFiles>((ref) => const OpenedFiles());

/// Message for a whole backup opened from another app: those only restore from Settings.
const fullBackupOpenedMessage =
    'This is a full SousBro backup, not a shared cookbook. To restore it, go to Settings → Backup → Restore.';

/// `/open-file?token=…`: a `.sousbro` file opened from another app. It's copied in, checked like
/// any backup (zip, sizes, manifest, every record), and previewed. Only a shared cookbook is
/// accepted here, and it's merged in only when the user taps Import.
class OpenCookbookScreen extends ConsumerStatefulWidget {
  const OpenCookbookScreen({super.key, required this.token});
  final String token;

  @override
  ConsumerState<OpenCookbookScreen> createState() => _OpenCookbookScreenState();
}

class _OpenCookbookScreenState extends ConsumerState<OpenCookbookScreen> {
  File? _file;
  OpenedBackup? _opened;
  String? _error;
  bool _fullBackup = false;
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _cleanUp();
    super.dispose();
  }

  Future<void> _cleanUp() async {
    final opened = _opened, file = _file;
    _opened = null;
    _file = null;
    await opened?.close();
    if (file != null && await file.exists()) await file.delete();
  }

  Future<void> _load() async {
    final service = ref.read(backupServiceProvider);
    try {
      if (service == null) throw const BackupException("SousBro couldn't read this file.");
      final dir = Directory('${(await getTemporaryDirectory()).path}/opened');
      await dir.create(recursive: true);
      final file = _file = File('${dir.path}/${const Uuid().v4()}$backupExtension');
      await ref.read(openedFilesProvider).copy(widget.token, file);
      final opened = await service.open(file);
      if (!mounted) {
        await opened.close();
        return;
      }
      if (!opened.isCookbook) {
        await opened.close();
        setState(() {
          _fullBackup = true;
          _error = fullBackupOpenedMessage;
        });
        return;
      }
      setState(() => _opened = opened);
    } on BackupException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on OpenedFileException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = damagedMessage);
    }
  }

  Future<void> _import() async {
    final opened = _opened;
    final service = ref.read(backupServiceProvider);
    if (opened == null || service == null) return;
    setState(() => _importing = true);
    try {
      final r = await service.restore(opened, RestoreMode.merge);
      final db = ref.read(databaseProvider);
      db.markTablesUpdated(db.allTables);
      if (!mounted) return;
      final id = opened.cookbook!.id;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Imported: ${r.added} new, ${r.updated} updated, ${r.kept} kept from this phone.')),
      );
      context.pushReplacement('/cookbook/$id');
    } catch (e) {
      if (mounted) {
        setState(() {
          _importing = false;
          _error = "Couldn't import this cookbook: ${e is BackupException ? e.message : e.runtimeType}.";
        });
      }
    }
  }

  void _close() => context.canPop() ? context.pop() : context.go('/');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final opened = _opened;
    final Widget body;
    if (_error != null) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(_error!, style: theme.textTheme.bodyLarge),
          const SizedBox(height: 24),
          if (_fullBackup)
            FilledButton(
              onPressed: () => context.pushReplacement('/settings/backup'),
              child: const Text('Open Backup & restore'),
            ),
          TextButton(onPressed: _close, child: const Text('Close')),
        ],
      );
    } else if (opened == null) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      final book = opened.cookbook!;
      final c = opened.counts;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Shared cookbook', style: theme.textTheme.labelLarge),
          const SizedBox(height: 8),
          Text(book.emoji == null ? book.name : '${book.emoji}  ${book.name}', style: theme.textTheme.headlineSmall),
          const SizedBox(height: 16),
          _row('Recipes', '${c.recipes}'),
          _row('Photos', '${c.photos}'),
          _row('Made with', 'SousBro ${opened.manifest.appVersion}'),
          _row('Made on', formatWhen(opened.manifest.createdAt)),
          const SizedBox(height: 16),
          Text(
            'Import adds this cookbook and its recipes to yours. Nothing on this phone is deleted, and '
            'your settings, meal plan and grocery list stay as they are. For a recipe you already have, '
            'the newer edit wins.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 24),
          FilledButton(
            key: const Key('open-cookbook-import'),
            onPressed: _importing ? null : _import,
            child: Text(_importing ? 'Importing…' : 'Import'),
          ),
          TextButton(onPressed: _importing ? null : _close, child: const Text('Cancel')),
        ],
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Open cookbook')),
      body: SingleChildScrollView(padding: const EdgeInsets.all(24), child: body),
    );
  }

  Widget _row(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        Text(value),
      ],
    ),
  );
}
