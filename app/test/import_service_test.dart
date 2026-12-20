import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/import/import_service.dart';
import 'package:sousbro/import/llm/client.dart';
import 'package:sousbro/import/web.dart';
import 'package:sousbro/settings/ai_settings.dart';

import 'helpers/fake_http.dart';

const hummusUrl = 'https://www.loveandlemons.com/hummus-recipe/';
const aboutUrl = 'https://www.loveandlemons.com/about/';
const ai = AiConfig(baseUrl: 'https://llm.example/v1', model: 'm', apiKey: 'sk-test');

(ImportService, FakeAdapter) service(Map<String, Route> routes, {AiConfig? config, FakeAdapter? llmAdapter}) {
  final adapter = FakeAdapter(routes);
  return (
    ImportService(
      web: WebImporter(dio: fakeDio(adapter)),
      loadAi: () async => config,
      llmFactory: (c) => LlmClient(c, dio: fakeDio(llmAdapter ?? FakeAdapter())),
    ),
    adapter,
  );
}

Future<List<ImportState>> states(ImportRun run) => run.states.toList();

void main() {
  test('schema page: starting, stages, success', () async {
    final (svc, _) = service({hummusUrl: html(fixture('loveandlemons_hummus.html'))});
    final run = svc.start(hummusUrl);
    expect(run.current, isA<ImportStarting>());
    final all = await states(run);
    expect(all.whereType<ImportInProgress>().map((s) => s.stage), ['starting', 'fetching page', 'reading recipe']);
    final done = all.last as ImportSucceeded;
    expect(done.recipe.title, 'BEST Hummus');
    expect(done.recipe.extractionMethod, 'schema');
  });

  test('share links are cleaned before fetching, and stored clean', () async {
    final (svc, adapter) = service({hummusUrl: html(fixture('loveandlemons_hummus.html'))});
    final all = await states(svc.start('$hummusUrl?utm_source=pin&fbclid=x'));
    expect(adapter.requests.single.uri.toString(), hummusUrl);
    expect((all.last as ImportSucceeded).recipe.sourceUrl, hummusUrl);
  });

  test('no recipe data and no key: needs_ai_key with the Settings message', () async {
    final (svc, _) = service({aboutUrl: html(fixture('loveandlemons_about.html'))});
    final last = (await states(svc.start(aboutUrl))).last as ImportFailed;
    expect(last.kind, ImportFailure.needsAiKey);
    expect(last.message, contains('Add a free API key in Settings'));
  });

  test('with a key, the LLM reads the page', () async {
    final draft = {
      'title': 'About',
      'ingredient_groups': [
        {
          'items': ['x'],
        },
      ],
    };
    final llm = FakeAdapter({'${ai.baseUrl}/chat/completions': chatReply(jsonEncode(draft))});
    final (svc, _) = service({aboutUrl: html(fixture('loveandlemons_about.html'))}, config: ai, llmAdapter: llm);
    final all = await states(svc.start(aboutUrl));
    expect(all.whereType<ImportInProgress>().map((s) => s.stage), contains('reading the page with AI'));
    expect(llm.requests, hasLength(1));
    // "x" isn't in the page: the grounding check rejects the made-up recipe.
    expect((all.last as ImportFailed).kind, ImportFailure.noRecipe);
  });

  for (final url in [
    'https://youtu.be/abcDEF12345?si=x',
    'https://www.youtube.com/shorts/abcDEF12345',
    'https://www.instagram.com/reel/C0dEreel/',
    'https://www.tiktok.com/@cook/video/7312345678901234567',
  ]) {
    test('video link $url: coming in the next update, nothing fetched', () async {
      final (svc, adapter) = service({});
      final last = (await states(svc.start(url))).last as ImportFailed;
      expect((last.kind, last.message), (ImportFailure.videoNotYet, 'Video import coming in the next update.'));
      expect(adapter.requests, isEmpty);
    });
  }

  test('invalid link', () async {
    final (svc, _) = service({});
    expect(((await states(svc.start('not a link'))).last as ImportFailed).kind, ImportFailure.invalidUrl);
  });

  test('blocked sites say so honestly', () async {
    final (svc, _) = service({hummusUrl: status(403)});
    final last = (await states(svc.start(hummusUrl))).last as ImportFailed;
    expect(last.kind, ImportFailure.blocked);
    expect(last.message, contains("doesn't try to get around"));
    expect(last.detail, contains('HTTP 403'));
  });

  test('404 and unreachable get their own messages', () async {
    final (svc, _) = service({aboutUrl: fails(DioExceptionType.connectionTimeout)});
    final notFound = (await states(svc.start(hummusUrl))).last as ImportFailed;
    expect(notFound.kind, ImportFailure.httpError);
    expect(notFound.message, contains("doesn't exist"));
    final down = (await states(svc.start(aboutUrl))).last as ImportFailed;
    expect(down.kind, ImportFailure.siteUnreachable);
  });

  test('cancel stops the fetch and ends with cancelled', () async {
    final gate = Completer<void>();
    final (svc, adapter) = service({
      hummusUrl: (req) async {
        await gate.future;
        throw DioException(requestOptions: req, type: DioExceptionType.cancel);
      },
    });
    final run = svc.start(hummusUrl);
    final all = states(run);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    run.cancel();
    gate.complete();
    final list = await all;
    expect(list.last, isA<ImportCancelled>());
    expect(list.whereType<ImportSucceeded>(), isEmpty);
    expect(run.isCancelled, isTrue);
    expect(adapter.requests, hasLength(lessThanOrEqualTo(1)));
  });
}
