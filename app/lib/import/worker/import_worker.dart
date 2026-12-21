import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/db/database.dart';
import '../../data/image_store.dart';
import '../../providers.dart';
import '../auto_translate.dart';
import '../llm/intro.dart';
import '../import_inbox.dart';
import '../import_service.dart';
import '../ocr/tessdata.dart';
import '../video/video_bridge.dart';
import 'import_queue.dart';

/// Channel between the import worker engine and ImportForegroundService.kt.
const workerChannel = MethodChannel('sousbro/import_worker');

/// The notification texts and wake-lock calls of [ImportQueue], sent to the service.
class ChannelQueueHost implements QueueHost {
  ChannelQueueHost([this.channel = workerChannel]);
  final MethodChannel channel;

  static String _title(int waiting) => waiting == 0 ? 'Importing recipe…' : 'Importing recipe… ($waiting more waiting)';

  static String _host(String url) => Uri.tryParse(url)?.host.replaceFirst('www.', '') ?? url;

  @override
  void begin(ImportJob job, int waiting) =>
      _send('begin', {'id': job.id, 'title': _title(waiting), 'text': _host(job.url)});

  @override
  void progress(ImportJob job, String stage, int waiting) =>
      _send('progress', {'id': job.id, 'title': _title(waiting), 'text': stage});

  @override
  void end(ImportJob job, InboxEntry? entry) => _send('end', {
    'id': job.id,
    'source': job.source.name,
    'outcome': entry == null ? 'cancelled' : (entry.ok ? 'ok' : 'failed'),
    'title': switch (entry) {
      null => null,
      InboxEntry(ok: false) => 'Import failed',
      _ when job.source == ImportSource.share => 'Recipe saved, tap to review',
      _ => 'Recipe ready to review',
    },
    'text': entry == null ? '' : (entry.ok ? (entry.title ?? '') : (entry.message ?? '')),
  });

  @override
  void dropped(ImportJob job) => _send('dropped', {'id': job.id});

  @override
  void idle() => _send('idle', null);

  void _send(String method, Object? args) {
    channel.invokeMethod<void>(method, args).catchError((Object e) {
      debugPrint('[sousbro] worker $method failed: $e');
    });
  }
}

/// Entry point of the headless import engine that ImportForegroundService runs (see main.dart).
/// It owns the one [ImportService] both entry points use; settings and the key are read from
/// disk at the start of every import.
Future<void> runImportWorker() async {
  WidgetsFlutterBinding.ensureInitialized();
  final db = AppDatabase();
  final bridge = MethodChannelVideoBridge();
  final container = ProviderContainer(
    overrides: [
      sharedPrefsProvider.overrideWithValue(await SharedPreferences.getInstance()),
      databaseProvider.overrideWithValue(db),
      imageStoreProvider.overrideWithValue(await ImageStore.open()),
      videoBridgeProvider.overrideWithValue(bridge),
      tessdataStoreProvider.overrideWithValue(await TessdataStore.open(sha256: bridge.sha256)),
    ],
  );
  final inbox = await ImportInbox.open();
  await inbox.failInterrupted().catchError((Object _) {}); // left running by a stopped worker
  await inbox.purge().catchError((Object _) => 0);
  final queue = ImportQueue(
    service: container.read(importServiceProvider),
    inbox: inbox,
    saveRecipe: db.saveRecipe,
    host: ChannelQueueHost(),
    purgeClips: () => bridge.purgeRetained(retainedClipTtl),
    autoTranslate: autoTranslateWith(
      container.read(recipeTranslatorProvider),
      container.read(aiSettingsStoreProvider).loadAutoTranslateLanguage,
    ),
    saveTranslation: db.saveTranslation,
    autoIntro: (recipe, token, onStage) async {
      if (!await container.read(aiSettingsStoreProvider).loadAutoWriteIntros()) return null;
      onStage('writing an intro');
      final out = await container.read(recipeIntroWriterProvider).write(recipe, cancelToken: token, onStage: onStage);
      return out is IntroWritten ? out.intro : null;
    },
  );
  await bridge.purgeRetained(retainedClipTtl).catchError((Object _) {});
  workerChannel.setMethodCallHandler((call) async {
    final args = call.arguments is Map ? (call.arguments as Map).cast<String, Object?>() : const <String, Object?>{};
    switch (call.method) {
      case 'enqueue':
        queue.enqueue(
          ImportJob(
            id: args['id']! as String,
            url: args['url']! as String,
            source: ImportSource.values.byName(args['source']! as String),
          ),
        );
      case 'cancel':
        return queue.cancel(args['id'] as String?);
      case 'cancelAll':
        return queue.cancelAll();
    }
    return null;
  });
  await workerChannel.invokeMethod<void>('ready'); // the service now sends what it has queued
}
