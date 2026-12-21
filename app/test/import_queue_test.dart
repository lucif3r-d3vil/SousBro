import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/import/import_inbox.dart';
import 'package:sousbro/import/import_service.dart';
import 'package:sousbro/import/web.dart';
import 'package:sousbro/import/worker/import_queue.dart';

import 'helpers/fake_http.dart';

const recipeUrl = 'https://greenbowl.example/fried-rice';
const aboutUrl = 'https://www.pantrypage.example/about/';

/// Records the queue's calls to the platform side, in order.
class FakeHost implements QueueHost {
  final calls = <String>[];
  final ends = <(String, InboxEntry?)>[];
  final _idle = StreamController<void>.broadcast();
  Future<void> get nextIdle => _idle.stream.first;

  @override
  void begin(ImportJob job, int waiting) => calls.add('begin ${job.id} waiting=$waiting');
  @override
  void progress(ImportJob job, String stage, int waiting) {}
  @override
  void end(ImportJob job, InboxEntry? entry) {
    calls.add('end ${job.id}');
    ends.add((job.id, entry));
  }

  @override
  void dropped(ImportJob job) => calls.add('dropped ${job.id}');

  @override
  void idle() {
    calls.add('idle');
    _idle.add(null);
  }
}

void main() {
  late Directory tmp;
  late ImportInbox inbox;
  late FakeHost host;
  late List<Recipe> saved;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('sousbro-queue-test-');
    inbox = ImportInbox(Directory('${tmp.path}/inbox'));
    host = FakeHost();
    saved = [];
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  ImportQueue queue(
    Map<String, Route> routes, {
    Future<void> Function(Recipe)? save,
    Duration? limit,
    AutoIntro? autoIntro,
  }) => ImportQueue(
    autoIntro: autoIntro,
    timeLimit: limit ?? importTimeLimit,
    service: ImportService(
      web: WebImporter(dio: fakeDio(FakeAdapter(routes))),
      loadAi: () async => null,
    ),
    inbox: inbox,
    saveRecipe: save ?? (r) async => saved.add(r),
    host: host,
  );

  test('two imports run one at a time, in order; a shared one is saved, a pasted one waits as a draft', () async {
    final q = queue({recipeUrl: html(fixture('greenbowl_fried_rice.html'))});
    final idle = host.nextIdle;
    q.enqueue(const ImportJob(id: 'a', url: recipeUrl, source: ImportSource.share));
    q.enqueue(const ImportJob(id: 'b', url: recipeUrl, source: ImportSource.paste));
    await idle;
    expect(host.calls, ['begin a waiting=0', 'end a', 'begin b waiting=0', 'end b', 'idle']);

    final a = (await inbox.get('a'))!;
    expect((a.ok, a.source, a.savedRecipeId), (true, ImportSource.share, saved.single.id));
    expect(a.recipe, isNull, reason: 'already in the DB');

    final b = (await inbox.get('b'))!;
    expect((b.ok, b.savedRecipeId), (true, null));
    expect(b.recipe!.title, saved.single.title, reason: 'pasted: a draft, saved only from review');
    expect(saved, hasLength(1));
  });

  test('auto-intro: a shared import is saved with its intro, a pasted draft keeps it; a failure is ignored', () async {
    var calls = 0;
    final q = queue(
      {recipeUrl: html(fixture('greenbowl_fried_rice.html'))},
      autoIntro: (recipe, token, stage) async {
        stage('writing an intro');
        if (++calls == 3) throw StateError('AI down');
        return RecipeIntro(text: 'About ${recipe.title}.', promptVersion: 'intro-v1', createdAt: DateTime.utc(2026));
      },
    );
    final idle = host.nextIdle;
    q.enqueue(const ImportJob(id: 'a', url: recipeUrl, source: ImportSource.share));
    q.enqueue(const ImportJob(id: 'b', url: recipeUrl, source: ImportSource.paste));
    q.enqueue(const ImportJob(id: 'c', url: recipeUrl, source: ImportSource.share));
    await idle;
    expect(saved.first.intro!.text, startsWith('About '));
    expect((await inbox.get('b'))!.recipe!.intro!.text, startsWith('About '), reason: 'kept in the inbox file');
    final c = (await inbox.get('c'))!;
    expect(c.ok, isTrue, reason: 'an intro failure never fails the import');
    expect(saved.last.intro, isNull);
  });

  test('a failure lands in the inbox with Details: header and "AI calls:"', () async {
    final q = queue({aboutUrl: html(fixture('pantrypage_about.html'))});
    final idle = host.nextIdle;
    q.enqueue(const ImportJob(id: 'f', url: aboutUrl, source: ImportSource.share));
    await idle;
    final f = (await inbox.get('f'))!;
    expect(f.ok, isFalse);
    expect(f.failure, ImportFailure.needsAiKey);
    expect(f.detail, contains('Entry: share'));
    expect(f.detail, contains('Provider: none'));
    expect(f.detail, endsWith('AI calls:\nno AI calls made'));
    expect(host.ends.single.$2?.id, 'f');
  });

  test('cancel: the running import ends without an inbox entry; a waiting one is dropped', () async {
    final never = Completer<ResponseBody>();
    final q = queue({recipeUrl: (_) => never.future});
    final idle = host.nextIdle;
    q.enqueue(const ImportJob(id: 'a', url: recipeUrl, source: ImportSource.share));
    q.enqueue(const ImportJob(id: 'b', url: recipeUrl, source: ImportSource.share));
    await Future<void>.delayed(Duration.zero);
    expect(q.cancel('b'), isTrue);
    expect(q.cancel(), isTrue); // the running one
    await idle;
    expect(host.calls, ['begin a waiting=0', 'dropped b', 'end a', 'idle']);
    expect(host.ends.single.$2, isNull);
    expect(await inbox.get('a'), isNull);
    never.complete(ResponseBody.fromString('', 404));
  });

  test('cancelAll: stops the running import, drops the waiting ones, then the service goes idle', () async {
    final never = Completer<ResponseBody>();
    final q = queue({recipeUrl: (_) => never.future});
    final idle = host.nextIdle;
    for (final id in ['a', 'b', 'c']) {
      q.enqueue(ImportJob(id: id, url: recipeUrl, source: ImportSource.paste));
    }
    await Future<void>.delayed(Duration.zero);
    expect(q.cancelAll(), 3);
    await idle;
    expect(host.calls, ['begin a waiting=0', 'dropped b', 'dropped c', 'end a', 'idle']);
    expect(await inbox.list(), isEmpty);
    expect(q.current, isNull);
    expect(q.waiting, isEmpty);
    never.complete(ResponseBody.fromString('', 404));
  });

  test('end always follows begin, also when saving fails', () async {
    final q = queue({
      recipeUrl: html(fixture('greenbowl_fried_rice.html')),
    }, save: (_) async => throw StateError('disk full'));
    final idle = host.nextIdle;
    q.enqueue(const ImportJob(id: 'a', url: recipeUrl, source: ImportSource.share));
    await idle;
    expect(host.calls, ['begin a waiting=0', 'end a', 'idle']);
    final a = (await inbox.get('a'))!;
    expect(a.ok, isFalse);
    expect(a.message, contains("couldn't be saved"));
  });

  test('the same id is not queued twice', () async {
    final q = queue({recipeUrl: html(fixture('greenbowl_fried_rice.html'))});
    final idle = host.nextIdle;
    q.enqueue(const ImportJob(id: 'a', url: recipeUrl, source: ImportSource.share));
    q.enqueue(const ImportJob(id: 'a', url: recipeUrl, source: ImportSource.share));
    await idle;
    expect(host.calls.where((c) => c.startsWith('begin')), hasLength(1));
  });

  group('inbox', () {
    test('round trip keeps the draft, its extraction method and the failure kind', () async {
      final r = Recipe.fromJson(
        jsonDecode(
          jsonEncode({
            'title': 'Dal',
            'servings': 2,
            'ingredient_groups': [
              {
                'name': 'Main',
                'items': [
                  {'raw': '1 cup lentils', 'quantity': 1, 'unit': 'cup', 'item': 'lentils'},
                ],
              },
            ],
            'steps': [
              {'text': 'Cook.', 'timer_sec': 600},
            ],
            'tags': ['quick'],
            'nutrition': {'kcal': 300},
            'source_url': 'https://x.example/dal',
          }),
        ) as Map<String, dynamic>,
        extractionMethod: 'video',
      );
      await inbox.put(
        InboxEntry(
          id: 'x',
          source: ImportSource.paste,
          url: 'https://x.example',
          createdAt: DateTime.utc(2026),
          recipe: r,
        ),
      );
      final back = (await inbox.get('x'))!.recipe!;
      expect(back.toJson(), r.toJson());
      expect(back.extractionMethod, 'video');
      expect(back.needsCheck, isTrue);

      await inbox.put(
        InboxEntry(
          id: 'y',
          source: ImportSource.share,
          url: 'u',
          createdAt: DateTime.utc(2026),
          failure: ImportFailure.videoNeedsGemini,
          message: 'm',
          detail: 'd',
        ),
      );
      expect((await inbox.get('y'))!.failure, ImportFailure.videoNeedsGemini);
    });

    test('remove, unknown and unsafe ids, and the 7-day purge', () async {
      await inbox.put(
        InboxEntry(
          id: 'old',
          source: ImportSource.share,
          url: 'u',
          createdAt: DateTime.now().toUtc(),
          failure: ImportFailure.failed,
        ),
      );
      expect(await inbox.get('../etc/passwd'), isNull);
      expect(await inbox.get('missing'), isNull);
      expect(await inbox.purge(now: DateTime.now()), 0);
      expect(await inbox.purge(now: DateTime.now().add(inboxTtl + const Duration(minutes: 1))), 1);
      expect(await inbox.get('old'), isNull);
      await inbox.remove('old'); // already gone: fine
    });
  });

  test('time cap: an import that runs too long is stopped and listed as failed, with Retry', () async {
    final never = Completer<ResponseBody>();
    final q = queue({recipeUrl: (_) => never.future}, limit: const Duration(milliseconds: 50));
    final idle = host.nextIdle;
    q.enqueue(const ImportJob(id: 'slow', url: recipeUrl, source: ImportSource.share));
    await idle;
    final e = (await inbox.get('slow'))!;
    expect(e.status, ImportStatus.failed);
    expect(e.message, contains('took longer than'));
    expect(e.detail, contains('AI calls:'));
    expect(host.calls, ['begin slow waiting=0', 'end slow', 'idle'], reason: 'the wake lock is released');
    expect(importTimeLimit, const Duration(minutes: 12));
  });

  test('statuses: queued while another runs, then running, then done', () async {
    final gate = Completer<void>();
    final q = queue({
      recipeUrl: (req) async {
        await gate.future;
        return html(fixture('greenbowl_fried_rice.html'))(req);
      },
    });
    final idle = host.nextIdle;
    q.enqueue(const ImportJob(id: 'a', url: recipeUrl, source: ImportSource.paste));
    q.enqueue(const ImportJob(id: 'b', url: recipeUrl, source: ImportSource.paste));
    // Both enqueues queued their writes in order (a queued, a running, b queued): wait for exactly
    // those, instead of polling until "a running" shows up (b's write could still be pending).
    await q.pendingWrites;
    expect((await inbox.get('a'))!.status, ImportStatus.running);
    final b = (await inbox.get('b'))!;
    expect((b.status, b.active), (ImportStatus.queued, true));
    gate.complete();
    await idle;
    final list = await inbox.list();
    expect([for (final e in list) e.status], everyElement(ImportStatus.done));
    expect(list.every((e) => e.awaitingReview), isTrue);
  });

  test('interrupted imports (worker stopped) become failed with Retry; saved ones go after 24 h', () async {
    final now = DateTime.now().toUtc();
    await inbox.put(
      InboxEntry(
        id: 'r',
        source: ImportSource.share,
        url: 'u',
        createdAt: now,
        status: ImportStatus.running,
        stage: 'Downloading',
      ),
    );
    await inbox.put(InboxEntry(id: 's', source: ImportSource.share, url: 'u', createdAt: now, savedRecipeId: 'x'));
    await inbox.failInterrupted();
    final r = (await inbox.get('r'))!;
    expect(r.status, ImportStatus.failed);
    expect(r.message, contains('interrupted'));
    expect(await inbox.purge(now: DateTime.now().add(finishedTtl + const Duration(minutes: 1))), 1);
    expect(await inbox.get('s'), isNull);
    expect(await inbox.get('r'), isNotNull, reason: 'failed ones stay for 7 days');
  });
}
