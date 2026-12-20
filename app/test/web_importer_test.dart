import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/import/import_result.dart';
import 'package:sousbro/import/llm/client.dart';
import 'package:sousbro/import/main_text.dart';
import 'package:sousbro/import/web.dart';
import 'package:sousbro/settings/ai_settings.dart';

import 'helpers/fake_http.dart';
import 'helpers/recipe_json.dart';

const hummusUrl = 'https://www.loveandlemons.com/hummus-recipe/';
const friedRiceUrl = 'https://minimalistbaker.com/easy-vegan-fried-rice/';
const inspiredUrl = 'https://www.inspiredtaste.net/15938/easy-and-smooth-hummus-recipe/';
const aboutUrl = 'https://www.loveandlemons.com/about/';

const cfChallenge =
    '<html><head><title>Just a moment...</title></head>'
    '<body><script>window._cf_chl_opt={}</script></body></html>';

const llmPage = '''<html><head><title>Dal Tadka</title>
<meta property="og:image" content="/img/dal.jpg"></head><body>
<header><nav>Home | Recipes | Shop</nav></header>
<article><h1>Dal Tadka</h1><p>A weeknight dal from my grandmother. Serves 4.</p>
<ul><li>1 katori toor dal</li><li>2-3 green chillies, slit</li><li>Salt to taste</li></ul>
<p>Pressure cook the dal, then temper with ghee and chillies. This takes a while to get right
but it is worth it every single time, trust me on this one.</p></article>
<footer>© Blog</footer><script>track()</script></body></html>''';
const llmUrl = 'https://blog.example/dal-tadka';
const llmDraft = {
  'title': 'Dal Tadka',
  'ingredient_groups': [
    {
      'items': ['1 katori toor dal', '2-3 green chillies, slit', 'Salt to taste'],
    },
  ],
  'steps': ['Pressure cook the dal, then temper with ghee and chillies.'],
};

const llmBase = 'https://llm.example/v1';
const llmChat = '$llmBase/chat/completions';

Recipe ok(Object r) {
  expect(r, isA<ResultOk>());
  return (r as ResultOk).recipe;
}

(WebImporter, FakeAdapter) importer(Map<String, Route> routes, {int maxBytes = maxPageBytes}) {
  final adapter = FakeAdapter(routes);
  return (WebImporter(dio: fakeDio(adapter), maxBytes: maxBytes), adapter);
}

(LlmClient, FakeAdapter) fakeLlm(List<Route> replies) {
  final adapter = FakeAdapter({llmChat: sequence(replies)});
  return (
    LlmClient(const AiConfig(baseUrl: llmBase, model: 'm', apiKey: 'sk-test'), dio: fakeDio(adapter)),
    adapter,
  );
}

void main() {
  // -- mapping vs. the legacy Python goldens ------------------------------------------------

  group('schema.org mapping matches the legacy server (golden files)', () {
    // Fields that legitimately differ from the Python output, with the reason. Everything else
    // must be identical.
    const knownDifferences = {
      // recipe-scrapers has a loveandlemons-specific scraper that reads the ingredient lines from
      // the page's HTML (with "▢" checkboxes and commas); the port uses the JSON-LD lines.
      'loveandlemons_hummus': {'ingredient_groups'},
      // recipeYield is "6 Servings (Makes 1 ½ cups)": recipe-scrapers misread it as "6 cups";
      // the port reads 6 servings and keeps the full yield as the note.
      'inspiredtaste_hummus': {'servings', 'notes'},
      'minimalistbaker_fried_rice': <String>{},
    };

    for (final MapEntry(key: name, value: skip) in knownDifferences.entries) {
      test(name, () {
        final golden = jsonDecode(fixture('golden/$name.json')) as Map<String, dynamic>;
        final recipe = parseHtml(fixture('$name.html'), golden['url'] as String) as Recipe;
        final got = jsonDecode(jsonEncode(recipeJson(recipe))) as Map<String, dynamic>;
        final want = golden['recipe'] as Map<String, dynamic>;
        for (final key in want.keys.where((k) => !skip.contains(k))) {
          expect(got[key], want[key], reason: '$name: $key');
        }
        expect(recipe.extractionMethod, 'schema');
      });
    }

    test('the known differences are what we expect', () {
      final hummus = parseHtml(fixture('loveandlemons_hummus.html'), hummusUrl) as Recipe;
      expect(hummus.ingredientGroups.single.items.map((i) => i.raw).first, '1½ cups cooked chickpeas (drained and rinsed)');
      expect(hummus.ingredientGroups.single.items, hasLength(9)); // same count as the server
      final inspired = parseHtml(fixture('inspiredtaste_hummus.html'), inspiredUrl) as Recipe;
      expect(inspired.servings, 6);
      expect(inspired.notes, 'Yield: 6 Servings (Makes 1 ½ cups)');
    });

    test('page without a recipe has no recipe data', () {
      final golden = jsonDecode(fixture('golden/loveandlemons_about.json')) as Map<String, dynamic>;
      expect(golden['status'], 'needs_llm_fallback');
      expect(parseHtml(fixture('loveandlemons_about.html'), aboutUrl), isA<NoRecipeData>());
    });

    for (final (name, url) in [
      ('loveandlemons_hummus', hummusUrl),
      ('minimalistbaker_fried_rice', friedRiceUrl),
      ('inspiredtaste_hummus', inspiredUrl),
    ]) {
      test('$name: every ingredient keeps its raw text', () {
        final recipe = parseHtml(fixture('$name.html'), url) as Recipe;
        for (final ing in recipe.ingredientGroups.expand((g) => g.items)) {
          expect(ing.raw, isNotEmpty);
          expect(ing.item, isNotEmpty);
        }
      });
    }
  });

  group('JSON-LD shapes', () {
    String page(Object ld, {String extra = ''}) =>
        '<html lang="en"><head><script type="application/ld+json">${jsonEncode(ld)}</script></head>'
        '<body>$extra</body></html>';

    test('@graph with HowToSection, HowToStep and plain strings', () {
      final ld = {
        '@context': 'https://schema.org',
        '@graph': [
          {'@type': 'WebPage', 'name': 'Not this'},
          {
            '@type': ['Recipe', 'NewsArticle'],
            'name': 'Masala Chai &amp; Toast',
            'author': {'@type': 'Person', 'name': 'Priya'},
            'recipeYield': 2,
            'prepTime': 'PT5M',
            'cookTime': 'PT1H10M',
            'keywords': ['chai, tea', 'Chai'],
            'recipeCuisine': ['Indian', 'Street'],
            'suitableForDiet': 'https://schema.org/VegetarianDiet',
            'image': {'@type': 'ImageObject', 'url': '/chai.jpg'},
            'recipeIngredient': ['2 cups water', '1 tsp tea leaves', ''],
            'recipeInstructions': [
              {
                '@type': 'HowToSection',
                'name': 'Tea',
                'itemListElement': [
                  {'@type': 'HowToStep', 'text': 'Boil the water.'},
                  {'@type': 'HowToStep', 'name': 'Steep', 'text': 'Add the tea and steep.'},
                ],
              },
              'Serve hot.\nEnjoy.',
            ],
          },
        ],
      };
      final r = parseHtml(page(ld), 'https://chai.example/recipe') as Recipe;
      expect(r.title, 'Masala Chai & Toast');
      expect(r.sourceAuthor, 'Priya');
      expect(r.servings, 2);
      expect((r.prepMin, r.cookMin, r.totalMin), (5, 70, 75)); // total = prep + cook when missing
      expect(r.tags, ['chai', 'tea']);
      expect(r.cuisine, 'Indian,Street');
      expect(r.diet, ['Vegetarian']);
      expect(r.imageUrl, 'https://chai.example/chai.jpg');
      expect(r.language, 'en');
      expect(r.ingredientGroups.single.items.map((i) => i.unit), ['cup', 'tsp']);
      expect(r.steps.map((s) => s.text), ['Tea', 'Boil the water.', 'Steep', 'Add the tea and steep.', 'Serve hot.', 'Enjoy.']);
      expect(r.sourcePlatform, 'chai.example');
    });

    test('top-level array, mainEntity and raw control characters', () {
      final json = jsonEncode([
        {
          '@type': 'WebPage',
          'mainEntity': {
            '@type': 'Recipe',
            'name': 'Poha',
            'recipeIngredient': ['2 cups poha'],
            'recipeInstructions': '<ol><li>Rinse poha.</li><li>Cook.</li></ol>',
          },
        },
      ]).replaceFirst('Rinse poha.', 'Rinse\npoha.'); // a raw newline inside a string: invalid JSON
      final html = '<html><head><script type="application/ld+json">$json</script></head></html>';
      final r = parseHtml(html, 'https://poha.example/') as Recipe;
      expect(r.title, 'Poha');
      expect(r.steps.map((s) => s.text), ['Rinse poha.', 'Cook.']);
    });

    test('recipe without ingredients needs the fallback', () {
      final r = parseHtml(page({'@type': 'Recipe', 'name': 'Empty'}), 'https://x.example/');
      expect((r as NoRecipeData).reason, contains('ingredients'));
    });

    test('basic microdata', () {
      const html = '''<html><body><div itemscope itemtype="http://schema.org/Recipe">
        <h1 itemprop="name">Lemon Rice</h1>
        <span itemprop="author" itemscope itemtype="http://schema.org/Person"><span itemprop="name">Anu</span></span>
        <meta itemprop="totalTime" content="PT20M">
        <img itemprop="image" src="/rice.jpg">
        <span itemprop="recipeYield">3 servings</span>
        <ul><li itemprop="recipeIngredient">1 cup cooked rice</li><li itemprop="recipeIngredient">1 lemon</li></ul>
        <div itemprop="recipeInstructions">Mix everything.</div>
        <div itemprop="review" itemscope itemtype="http://schema.org/Review"><span itemprop="name">Great</span></div>
      </div></body></html>''';
      final r = parseHtml(html, 'https://rice.example/lemon') as Recipe;
      expect(r.title, 'Lemon Rice');
      expect(r.sourceAuthor, 'Anu');
      expect(r.totalMin, 20);
      expect(r.servings, 3);
      expect(r.imageUrl, 'https://rice.example/rice.jpg');
      expect(r.ingredientGroups.single.items, hasLength(2));
      expect(r.steps.single.text, 'Mix everything.');
    });

    test('durations and yields', () {
      expect(parseMinutes('PT1H30M'), 90);
      expect(parseMinutes('P0DT0H15M'), 15);
      expect(parseMinutes('PT90S'), 2);
      expect(parseMinutes('20'), 20);
      expect(parseMinutes('1 hour 10 mins'), 70);
      expect(parseMinutes('soon'), isNull);
      expect(parseYield('4'), (4.0, null));
      expect(parseYield('4 servings'), (4.0, null));
      expect(parseYield('Serves 6'), (6.0, null));
      expect(parseYield('6 cups'), (null, 'Yield: 6 cups'));
      expect(parseYield('one loaf'), (null, 'Yield: one loaf'));
    });
  });

  // -- fetching --------------------------------------------------------------------------------

  group('fetch', () {
    test('end to end, as a mobile browser', () async {
      final (web, adapter) = importer({hummusUrl: html(fixture('loveandlemons_hummus.html'))});
      final r = ok(await web.importUrl(hummusUrl));
      expect(r.title, 'BEST Hummus');
      expect(r.sourceUrl, hummusUrl);
      expect(adapter.requests.single.headers['User-Agent'], contains('Mobile'));
      expect(adapter.requests.where((q) => q.uri.path == '/robots.txt'), isEmpty);
    });

    test('http:// links are fetched over https', () async {
      final (web, adapter) = importer({hummusUrl: html(fixture('loveandlemons_hummus.html'))});
      ok(await web.importUrl('http://www.loveandlemons.com/hummus-recipe/'));
      expect(adapter.requests.single.uri.scheme, 'https');
    });

    test('follows redirects and records the final URL', () async {
      const short = 'https://example.test/r/hummus';
      final (web, _) = importer({short: redirect(hummusUrl), hummusUrl: html(fixture('loveandlemons_hummus.html'))});
      expect(ok(await web.importUrl(short)).sourceUrl, hummusUrl);
    });

    test('redirect loops stop', () async {
      const a = 'https://a.example/1';
      final (web, _) = importer({a: redirect(a)});
      expect((await web.importUrl(a) as ResultFailed).detail, contains('too many redirects'));
    });

    test('size cap while streaming', () async {
      final (web, _) = importer({hummusUrl: html(fixture('loveandlemons_hummus.html'))}, maxBytes: 10000);
      final r = await web.importUrl(hummusUrl) as ResultFailed;
      expect(r.reason, FailReason.tooLarge);
    });

    test('size cap from content-length', () async {
      final (web, _) = importer({
        hummusUrl: html('<html></html>', headers: {'content-length': '${maxPageBytes + 1}'}),
      });
      expect((await web.importUrl(hummusUrl) as ResultFailed).reason, FailReason.tooLarge);
    });

    test('HTTP errors keep their status', () async {
      final (web, _) = importer({});
      final r = await web.importUrl(hummusUrl) as ResultFailed;
      expect((r.reason, r.httpStatus), (FailReason.httpError, 404));
    });

    test('plain 5xx is an HTTP error, not a block', () async {
      final (web, _) = importer({hummusUrl: status(503)});
      expect((await web.importUrl(hummusUrl) as ResultFailed).detail, contains('HTTP 503'));
    });

    test('non-HTML is rejected', () async {
      final (web, _) = importer({
        hummusUrl: (_) => ResponseBody.fromString(
          '%PDF',
          200,
          headers: {
            'content-type': ['application/pdf'],
          },
        ),
      });
      final r = await web.importUrl(hummusUrl) as ResultFailed;
      expect((r.reason, r.detail), (FailReason.notHtml, 'not an HTML page (application/pdf)'));
    });

    for (final type in [DioExceptionType.connectionError, DioExceptionType.receiveTimeout]) {
      test('${type.name} means unreachable', () async {
        final (web, _) = importer({hummusUrl: fails(type)});
        expect((await web.importUrl(hummusUrl) as ResultFailed).reason, FailReason.unreachable);
      });
    }

    test('cancel propagates as a DioException', () async {
      final (web, _) = importer({hummusUrl: fails(DioExceptionType.cancel)});
      await expectLater(
        web.importUrl(hummusUrl),
        throwsA(isA<DioException>().having((e) => e.type, 'type', DioExceptionType.cancel)),
      );
    });

    for (final url in ['', 'not a url', 'ftp://example.com/x', 'file:///etc/passwd']) {
      test('invalid URL "$url"', () async {
        final (web, adapter) = importer({});
        expect((await web.importUrl(url) as ResultFailed).reason, FailReason.invalidUrl);
        expect(adapter.requests, isEmpty);
      });
    }
  });

  group('blocked sites', () {
    for (final code in [401, 402, 403, 429]) {
      test('HTTP $code is blocked', () async {
        final (web, _) = importer({hummusUrl: status(code)});
        final r = await web.importUrl(hummusUrl) as ResultBlocked;
        expect((r.httpStatus, r.sourceUrl), (code, hummusUrl));
        expect(r.reason, contains('HTTP $code'));
      });
    }

    test('Cloudflare challenge header', () async {
      final (web, _) = importer({hummusUrl: html(cfChallenge, status: 503, headers: {'cf-mitigated': 'challenge'})});
      expect((await web.importUrl(hummusUrl) as ResultBlocked).httpStatus, 503);
    });

    test('bot-wall page with 200', () async {
      final (web, _) = importer({hummusUrl: html(cfChallenge)});
      final r = await web.importUrl(hummusUrl) as ResultBlocked;
      expect((r.httpStatus, r.reason), (200, 'bot-wall page'));
    });

    test('blocked after a redirect reports the final URL', () async {
      const short = 'https://example.test/r/hummus';
      final (web, _) = importer({short: redirect(hummusUrl, 302), hummusUrl: status(403)});
      expect((await web.importUrl(short) as ResultBlocked).sourceUrl, hummusUrl);
    });

    test('a normal page without a recipe is not a bot wall', () {
      expect(looksLikeBotWall(fixture('loveandlemons_about.html')), isFalse);
    });
  });

  // -- no key / LLM fallback -------------------------------------------------------------------

  group('LLM fallback', () {
    test('without a key: needs_ai_key', () async {
      final (web, _) = importer({aboutUrl: html(fixture('loveandlemons_about.html'))});
      final r = await web.importUrl(aboutUrl);
      expect(r, isA<ResultNeedsAiKey>());
      expect((r as ResultNeedsAiKey).sourceUrl, aboutUrl);
    });

    test('main text strips page chrome', () {
      final text = mainText(html_parser.parse(llmPage));
      expect(text, contains('1 katori toor dal'));
      for (final noise in ['Home | Recipes', 'track()', '© Blog']) {
        expect(text, isNot(contains(noise)));
      }
    });

    test('main text is capped', () {
      final text = mainText(html_parser.parse(fixture('loveandlemons_about.html')), maxChars: 500);
      expect(text.length, inInclusiveRange(1, 500));
    });

    test('ok with the llm method, og:image and parsed units', () async {
      final (llm, llmCalls) = fakeLlm([chatReply(jsonEncode(llmDraft))]);
      final (web, _) = importer({llmUrl: html(llmPage)});
      final r = ok(await web.importUrl(llmUrl, llm: llm));
      expect(r.extractionMethod, 'llm');
      expect(r.needsCheck, isTrue);
      expect(r.sourceUrl, llmUrl);
      expect(r.imageUrl, 'https://blog.example/img/dal.jpg');
      expect(r.sourcePlatform, 'blog.example');
      expect(r.ingredientGroups.first.items.first.unit, 'katori');
      final request = llmCalls.requests.single;
      expect(request.headers['Authorization'], 'Bearer sk-test');
      final messages = jsonBody(request)['messages'] as List;
      expect((messages[1] as Map)['content'], isNot(contains('Home | Recipes')));
    });

    test('schema pages never call the LLM', () async {
      final (llm, llmCalls) = fakeLlm([]);
      final (web, _) = importer({});
      final r = ok(await web.importHtml(hummusUrl, fixture('loveandlemons_hummus.html'), llm: llm));
      expect(r.extractionMethod, 'schema');
      expect(llmCalls.requests, isEmpty);
    });

    test('bot walls are never sent to the LLM', () async {
      final (llm, llmCalls) = fakeLlm([]);
      final (web, _) = importer({});
      expect(await web.importHtml(hummusUrl, cfChallenge, llm: llm), isA<ResultBlocked>());
      expect(llmCalls.requests, isEmpty);
    });

    test('invalid output twice: failed, no recipe', () async {
      final (llm, _) = fakeLlm([chatReply('nope'), chatReply('still nope')]);
      final (web, _) = importer({});
      final r = await web.importHtml(llmUrl, llmPage, llm: llm) as ResultFailed;
      expect(r.reason, FailReason.noRecipe);
      expect(r.detail, contains('invalid after retry'));
    });

    test('a rejected key is an AI error, and the key is not in the message', () async {
      final (llm, _) = fakeLlm([
        (_) => ResponseBody.fromString('{"error": {"message": "API key not valid"}}', 401),
      ]);
      final (web, _) = importer({});
      final r = await web.importHtml(llmUrl, llmPage, llm: llm) as ResultFailed;
      expect(r.reason, FailReason.aiError);
      expect(r.detail, contains('API key not valid'));
      expect(r.detail, isNot(contains('sk-test')));
    });
  });
}
