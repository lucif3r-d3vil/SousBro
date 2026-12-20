# Testing

```bash
cd app
flutter analyze
flutter test
```

Tests never touch the network: HTTP goes through a fake dio adapter (`test/helpers/fake_http.dart`),
and the video engine and AI clients are faked.

## Fixtures (`app/test/fixtures/`)

Every fixture is **synthetic**: invented recipes on invented `.example` sites, written for SousBro.
Never commit pages, captions or metadata copied from real sites. Add a made-up page with the same
structure instead.

| File | What it covers |
|---|---|
| `pantrypage_lentil_soup.html` | JSON-LD `@graph`, `HowToStep`, a WP Recipe Maker card with named ingredient groups, og:image, page > 10 KB (size cap test) |
| `greenbowl_fried_rice.html` | `@graph`, `HowToSection`, `NutritionInformation`, author list, a Tasty Recipes card, microdata markup |
| `spoonful_white_bean_hummus.html` | two JSON-LD blocks without `@graph`, a wordy `recipeYield`, text instructions |
| `pantrypage_about.html` | a page with JSON-LD but no Recipe (LLM fallback / needs a key) |
| `botwall_challenge.html` | a bot-protection challenge page |
| `video/ytdlp_*.json` | yt-dlp metadata for a YouTube Short (caption with ingredients) and an Instagram reel (caption without) |
| `ingredient_cases.json` | the ingredient parser spec: input line -> expected fields |
| `llm_prompts.json` | the original web extraction prompt, which `prompts.dart` must keep verbatim |

## Golden files (`app/test/fixtures/golden/`)

Each schema page has a golden JSON: the Recipe JSON the mapper produces (minus id and timestamps).
They are reviewed snapshots. After an intended mapper change:

```bash
UPDATE_GOLDENS=1 flutter test test/web_importer_test.dart
git diff test/fixtures/golden/   # review every change before committing
```

## Theme goldens (`app/test/goldens/`)

One screenshot per theme (Light, Dark, AMOLED black) of a sample screen, with the bundled fonts.
Rendering differs slightly between platforms; they are made on Linux. After an intended theme change:

```bash
flutter test test/theme_test.dart --update-goldens
```

## Forcing the LLM fallback by hand

To try the AI path on a page that has recipe data, remove its JSON-LD and serve it from any host:

```bash
python3 -c 'import re,sys; s=open(sys.argv[1]).read(); open(sys.argv[2],"w").write(re.sub(r"(?is)<script[^>]*application/ld\+json[^>]*>.*?</script\s*>", "", s))' page.html page-no-jsonld.html
```

`*-no-jsonld.html` files are git-ignored.

## History

The importers were first written as a Python server. The web importer, ingredient parser, LLM
fallback and video importer were ported to Dart line by line and checked against the same cases.
The server was then removed. Its code is in the git history before the commit that removed
`legacy/`.
