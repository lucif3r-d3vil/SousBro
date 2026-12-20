import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/data/db/database.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/import/import_cleanup.dart';
import 'package:sousbro/import/import_inbox.dart';
import 'package:sousbro/import/import_service.dart';
import 'package:sousbro/ui/imports_screen.dart';

const _url = 'https://greenbowl.example/fried-rice';
final _t = DateTime.utc(2026, 12, 1);

Recipe _recipe(String id) => Recipe(id: id, title: 'Recipe $id', createdAt: _t, updatedAt: _t);

InboxEntry _entry(String id, {ImportStatus? status, String? saved, Recipe? draft, bool failed = false}) => InboxEntry(
  id: id,
  source: ImportSource.paste,
  url: _url,
  createdAt: _t,
  status: status,
  savedRecipeId: saved,
  recipe: draft,
  failure: failed ? ImportFailure.failed : null,
  message: failed ? 'no recipe' : null,
);

void main() {
  late Directory tmp;
  late ImportInbox inbox;
  late AppDatabase db;
  late ImportsCleaner cleaner;
  late List<String> calls;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('sousbro-cleanup-test-');
    inbox = ImportInbox(Directory('${tmp.path}/inbox'));
    db = AppDatabase(NativeDatabase.memory());
    calls = [];
    cleaner = ImportsCleaner(
      inbox: inbox,
      cancel: (id) async => calls.add('cancel $id'),
      cancelAll: () async => calls.add('cancelAll'),
      discardClips: (id) async => calls.add('clips $id'),
      clearNotification: (id) async => calls.add('notification $id'),
    );
    await db.saveRecipe(_recipe('saved'));
    for (final e in [
      _entry('saved', saved: 'saved'),
      _entry('failed', failed: true),
      _entry('draft', draft: _recipe('draft')),
      _entry('running', status: ImportStatus.running),
      _entry('queued', status: ImportStatus.queued),
    ]) {
      await inbox.put(e);
    }
  });
  tearDown(() async {
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  Future<Set<String>> ids() async => {for (final e in await inbox.list()) e.id};

  test('remove one: deletes its clips and notification; a running one is cancelled first', () async {
    await cleaner.remove((await inbox.get('running'))!);
    await cleaner.remove((await inbox.get('saved'))!);
    expect(calls, ['cancel running', 'clips running', 'notification running', 'clips saved', 'notification saved']);
    expect(await ids(), {'failed', 'draft', 'queued'});
    expect(await db.getRecipe('saved'), isNotNull, reason: 'removing an entry never deletes its recipe');
  });

  test('Clear finished: saved + failed only, with their clips', () async {
    expect(await cleaner.clearFinished(), 2);
    expect(await ids(), {'draft', 'running', 'queued'});
    expect(calls, containsAll(['clips saved', 'clips failed']));
    expect(calls, isNot(contains('cancelAll')));
    expect(await db.getRecipe('saved'), isNotNull);
  });

  test('Cancel all running/queued: one cancelAll (the service stops when empty), finished ones stay', () async {
    expect(await cleaner.cancelActive(), 2);
    expect(calls.where((c) => c == 'cancelAll'), hasLength(1));
    expect(await ids(), {'saved', 'failed', 'draft'});
    expect(calls, containsAll(['clips running', 'clips queued']));
  });

  test('Cancel all with nothing running does not call the service', () async {
    await cleaner.cancelActive();
    calls.clear();
    expect(await cleaner.cancelActive(), 0);
    expect(calls, isEmpty);
  });

  test('Clear all keeps unreviewed drafts unless asked, and never saved recipes', () async {
    expect(await cleaner.clearAll(), 4);
    expect(await ids(), {'draft'});
    expect(await db.getRecipe('saved'), isNotNull);
  });

  test('Clear all with "also discard unreviewed drafts" removes the draft too', () async {
    expect(await cleaner.clearAll(drafts: ClearDrafts.discard), 5);
    expect(await ids(), isEmpty);
    expect(calls, contains('clips draft'));
    expect(await db.getRecipe('saved'), isNotNull);
  });

  testWidgets('Clear all dialog: unticked keeps drafts, ticked discards them, Cancel pops null', (tester) async {
    final results = <ClearDrafts?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                results.add(await showDialog<ClearDrafts>(context: context, builder: (_) => const ClearAllDialog())),
            child: const Text('open'),
          ),
        ),
      ),
    );
    Future<void> run(List<String> taps) async {
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      for (final t in taps) {
        await tester.tap(find.text(t).last);
        await tester.pumpAndSettle();
      }
    }

    await run(['Clear all']);
    await run(['Also discard unreviewed drafts', 'Clear all']);
    await run(['Cancel']);
    expect(results, [ClearDrafts.keep, ClearDrafts.discard, null]);
  });
}
