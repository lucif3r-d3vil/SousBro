import 'dart:convert';
import 'dart:io';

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

// Synthetic fixture pages (test/fixtures, made-up sites): name -> URL.
const lentilUrl = 'https://www.pantrypage.example/red-lentil-soup/';
const riceUrl = 'https://greenbowl.example/quick-veggie-fried-rice/';
const hummusUrl = 'https://www.spoonful.example/recipes/lemony-white-bean-hummus/';
const aboutUrl = 'https://www.pantrypage.example/about/';
const schemaPages = [
  ('pantrypage_lentil_soup', lentilUrl),
  ('greenbowl_fried_rice', riceUrl),
  ('spoonful_white_bean_hummus', hummusUrl),
];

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
  // -- schema.org mapping on the synthetic fixture pages -----------------------------------------

  group('schema.org mapping (golden files)', () {
    // Golden files are reviewed snapshots of the mapper's output. After an intended change run
    //   UPDATE_GOLDENS=1 flutter test test/web_importer_test.dart
    // and review the diff in test/fixtures/golden/ before committing.
    final update = Platform.environment['UPDATE_GOLDENS'] == '1';
    for (final (name, url) in schemaPages) {
      test(name, () {
        final recipe = parseHtml(fixture('$name.html'), url) as Recipe;
        final got = jsonDecode(jsonEncode({'url': url, 'recipe': recipeJson(recipe)}));
        final file = File('test/fixtures/golden/$name.json');
        if (update) file.writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(got)}\n');
        expect(got, jsonDecode(file.readAsStringSync()));
        expect(recipe.extractionMethod, 'schema');
      });

      test('$name: every ingredient keeps its raw text', () {
        final recipe = parseHtml(fixture('$name.html'), url) as Recipe;
        for (final ing in recipe.ingredientGroups.expand((g) => g.items)) {
          expect(ing.raw, isNotEmpty);
          expect(ing.item, isNotEmpty);
        }
      });
    }

    test('@graph + WP Recipe Maker card: named groups from the card, checkbox glyphs dropped', () {
      final r = parseHtml(fixture('pantrypage_lentil_soup.html'), lentilUrl) as Recipe;
      expect(r.title, 'Cozy Red Lentil Soup');
      expect(r.ingredientGroups.map((g) => g.name), ['For the soup', 'To finish']);
      expect(r.ingredientGroups.first.items.first.raw, '1 tbsp olive oil');
      final garlic = r.ingredientGroups.first.items[2];
      expect((garlic.quantity, garlic.quantityMax, garlic.unit), (2, 3, 'clove'));
      expect((r.servings, r.prepMin, r.cookMin, r.totalMin), (4, 10, 25, 35));
      expect(r.sourceAuthor, 'Mara Quill');
      expect(r.imageUrl, 'https://www.pantrypage.example/img/lentil-soup-og.jpg'); // og:image first
      expect(r.steps, hasLength(4));
    });

    test('HowToSection steps, nutrition and a Tasty Recipes card', () {
      final r = parseHtml(fixture('greenbowl_fried_rice.html'), riceUrl) as Recipe;
      expect(r.ingredientGroups.map((g) => g.name), ['Rice', 'Sauce']);
      expect(r.steps.map((s) => s.text), contains('Pour over the sauce, toss, and top with the green onions.'));
      expect((r.nutrition?.kcal, r.nutrition?.fatG), (412, 12.5));
      expect(r.totalMin, 17); // prep + cook when totalTime is missing
      expect(r.sourceAuthor, 'Theo Brightwater');
    });

    test('two JSON-LD blocks, no @graph: servings from a wordy recipeYield, the rest kept as a note', () {
      final r = parseHtml(fixture('spoonful_white_bean_hummus.html'), hummusUrl) as Recipe;
      expect(r.servings, 6);
      expect(r.notes, 'Yield: 6 Servings (Makes 1 ½ cups)');
      expect(r.ingredientGroups.single.items, hasLength(7));
      expect(r.steps, hasLength(3));
    });

    test('page without a recipe has no recipe data', () {
      expect(parseHtml(fixture('pantrypage_about.html'), aboutUrl), isA<NoRecipeData>());
    });

    test('bot-wall page is recognised', () {
      expect(looksLikeBotWall(fixture('botwall_challenge.html')), isTrue);
    });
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
      final (web, adapter) = importer({lentilUrl: html(fixture('pantrypage_lentil_soup.html'))});
      final r = ok(await web.importUrl(lentilUrl));
      expect(r.title, 'Cozy Red Lentil Soup');
      expect(r.sourceUrl, lentilUrl);
      expect(adapter.requests.single.headers['User-Agent'], contains('Mobile'));
      expect(adapter.requests.where((q) => q.uri.path == '/robots.txt'), isEmpty);
    });

    test('http:// links are fetched over https', () async {
      final (web, adapter) = importer({lentilUrl: html(fixture('pantrypage_lentil_soup.html'))});
      ok(await web.importUrl('http://www.pantrypage.example/red-lentil-soup/'));
      expect(adapter.requests.single.uri.scheme, 'https');
    });

    test('follows redirects and records the final URL', () async {
      const short = 'https://example.test/r/hummus';
      final (web, _) = importer({short: redirect(lentilUrl), lentilUrl: html(fixture('pantrypage_lentil_soup.html'))});
      expect(ok(await web.importUrl(short)).sourceUrl, lentilUrl);
    });

    test('redirect loops stop', () async {
      const a = 'https://a.example/1';
      final (web, _) = importer({a: redirect(a)});
      expect((await web.importUrl(a) as ResultFailed).detail, contains('too many redirects'));
    });

    test('size cap while streaming', () async {
      final (web, _) = importer({lentilUrl: html(fixture('pantrypage_lentil_soup.html'))}, maxBytes: 10000);
      final r = await web.importUrl(lentilUrl) as ResultFailed;
      expect(r.reason, FailReason.tooLarge);
    });

    test('size cap from content-length', () async {
      final (web, _) = importer({
        lentilUrl: html('<html></html>', headers: {'content-length': '${maxPageBytes + 1}'}),
      });
      expect((await web.importUrl(lentilUrl) as ResultFailed).reason, FailReason.tooLarge);
    });

    test('HTTP errors keep their status', () async {
      final (web, _) = importer({});
      final r = await web.importUrl(lentilUrl) as ResultFailed;
      expect((r.reason, r.httpStatus), (FailReason.httpError, 404));
    });

    test('plain 5xx is an HTTP error, not a block', () async {
      final (web, _) = importer({lentilUrl: status(503)});
      expect((await web.importUrl(lentilUrl) as ResultFailed).detail, contains('HTTP 503'));
    });

    test('non-HTML is rejected', () async {
      final (web, _) = importer({
        lentilUrl: (_) => ResponseBody.fromString(
          '%PDF',
          200,
          headers: {
            'content-type': ['application/pdf'],
          },
        ),
      });
      final r = await web.importUrl(lentilUrl) as ResultFailed;
      expect((r.reason, r.detail), (FailReason.notHtml, 'not an HTML page (application/pdf)'));
    });

    for (final type in [DioExceptionType.connectionError, DioExceptionType.receiveTimeout]) {
      test('${type.name} means unreachable', () async {
        final (web, _) = importer({lentilUrl: fails(type)});
        expect((await web.importUrl(lentilUrl) as ResultFailed).reason, FailReason.unreachable);
      });
    }

    test('cancel propagates as a DioException', () async {
      final (web, _) = importer({lentilUrl: fails(DioExceptionType.cancel)});
      await expectLater(
        web.importUrl(lentilUrl),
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
        final (web, _) = importer({lentilUrl: status(code)});
        final r = await web.importUrl(lentilUrl) as ResultBlocked;
        expect((r.httpStatus, r.sourceUrl), (code, lentilUrl));
        expect(r.reason, contains('HTTP $code'));
      });
    }

    test('Cloudflare challenge header', () async {
      final (web, _) = importer({lentilUrl: html(cfChallenge, status: 503, headers: {'cf-mitigated': 'challenge'})});
      expect((await web.importUrl(lentilUrl) as ResultBlocked).httpStatus, 503);
    });

    test('bot-wall page with 200', () async {
      final (web, _) = importer({lentilUrl: html(cfChallenge)});
      final r = await web.importUrl(lentilUrl) as ResultBlocked;
      expect((r.httpStatus, r.reason), (200, 'bot-wall page'));
    });

    test('blocked after a redirect reports the final URL', () async {
      const short = 'https://example.test/r/hummus';
      final (web, _) = importer({short: redirect(lentilUrl, 302), lentilUrl: status(403)});
      expect((await web.importUrl(short) as ResultBlocked).sourceUrl, lentilUrl);
    });

    test('a normal page without a recipe is not a bot wall', () {
      expect(looksLikeBotWall(fixture('pantrypage_about.html')), isFalse);
    });
  });

  // -- no key / LLM fallback -------------------------------------------------------------------

  group('LLM fallback', () {
    test('without a key: needs_ai_key', () async {
      final (web, _) = importer({aboutUrl: html(fixture('pantrypage_about.html'))});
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
      final text = mainText(html_parser.parse(fixture('pantrypage_about.html')), maxChars: 500);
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
      final r = ok(await web.importHtml(lentilUrl, fixture('pantrypage_lentil_soup.html'), llm: llm));
      expect(r.extractionMethod, 'schema');
      expect(llmCalls.requests, isEmpty);
    });

    test('bot walls are never sent to the LLM', () async {
      final (llm, llmCalls) = fakeLlm([]);
      final (web, _) = importer({});
      expect(await web.importHtml(lentilUrl, cfChallenge, llm: llm), isA<ResultBlocked>());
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
