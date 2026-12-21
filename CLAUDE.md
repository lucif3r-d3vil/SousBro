# SousBro

SousBro is a free, open-source recipe saver for Android. Share a link (a food blog, and soon Instagram reels, TikTok and YouTube), a photo or some text, and SousBro turns it into a clean, structured recipe. You can then organize it, scale it, cook from it, plan meals and build grocery lists.

It's an open alternative to RecipeBro, with three key differences:
- **No import limits.** Everything runs on the phone. AI steps use your own API key (a free Gemini key is enough).
- **No server, no account.** There is no SousBro backend. The phone fetches pages and calls the AI provider directly, and that's all.
- **Android-first, offline-first, open formats.** Your recipes live in a local database on your device. No lock-in.

## Architecture

- **Standalone Flutter app.** There is no server and no server mode. Don't add one, and don't add code paths that assume one.
- **Everything happens on the device:** fetching pages, parsing schema.org data, ingredient parsing, AI extraction and storage.
- **Bring your own key.** The user picks an OpenAI-compatible provider (Gemini, OpenRouter or a custom base URL) and enters their own API key. Keys for other providers may be stored too: they are fallbacks (see Import pipeline). The key lives in `flutter_secure_storage` only, never in `shared_preferences`, logs, error details or exports.
- **Network:** HTTPS only, and only to the AI providers the user stored a key for (the selected one, then fallbacks; for OpenRouter that includes its public models list), and to the recipe sites the user shares (for YouTube that includes its oEmbed endpoint). Three exceptions use GitHub, and nothing else may use those hosts: yt-dlp updates for the video engine (`api.github.com`, `github.com`); the OCR language data (`github.com/tesseract-ocr/tessdata_fast|best`, redirected to `raw.githubusercontent.com`), downloaded only after the user agrees, with pinned SHA-256 checksums; and SousBro's own app updates (`api.github.com/repos/lucif3r-d3vil/SousBro/releases`, and release downloads from `github.com` redirected to `objects.githubusercontent.com` / `release-assets.githubusercontent.com`; `updateHosts` in `lib/update/updater.dart` checks every redirect). Discover (see below) searches YouTube through yt-dlp (the hosts yt-dlp already uses) and loads card thumbnails from `i.ytimg.com` only: URLs built from a validated video id, fetched only while the Discover screen is open, no cookies, no redirects, cached on disk with a size cap and evicted with the results; nothing else may use that host. When a Discover search fails with a network-type error, one request to `https://www.youtube.com/generate_204` (8 s, no redirects) checks whether the phone is really offline; nothing else calls it. "Search on YouTube" buttons only open a YouTube link in the YouTube app or browser (an intent, not a fetch). No cleartext, no analytics, no other hosts.
- **Developer scripts are not the app:** `scripts/nutrition/build_nutrition.py` downloads the USDA FoodData Central CSVs from `fdc.nal.usda.gov` (pinned SHA-256, cached in `~/.cache/sousbro-fdc`, never committed). The app itself never contacts USDA; it only reads the bundled `assets/nutrition/foods.json`.
- **Works without a key:** pages with schema.org recipe data import with no AI at all. Steps that need AI (LLM fallback, video) tell the user to add a free key in Settings.

## Repo layout

```
sousbro/
├── app/                      # the Flutter app (Android first, then iOS/desktop)
│   ├── lib/
│   │   ├── data/             # Recipe model, drift DB (+ drift_schemas/ for migrations), local image store
│   │   ├── import/           # on-device import pipeline
│   │   │   ├── import_service.dart   # routes a link, emits ImportState stream
│   │   │   ├── web.dart              # fetch + schema.org JSON-LD/microdata mapping
│   │   │   ├── main_text.dart        # readable-text extraction for the LLM
│   │   │   ├── ingredients.dart      # deterministic ingredient parser
│   │   │   ├── share_url.dart        # clean share links, detect video links
│   │   │   ├── import_inbox.dart     # results of background imports (JSON files), read by the app
│   │   │   ├── background_import.dart # the app's client of the import service (queue, cancel, events)
│   │   │   ├── worker/               # headless import engine: entry point + one-at-a-time queue
│   │   │   ├── video/                # VideoBridge (yt-dlp channel), video importer, engine updates
│   │   │   ├── ocr/                  # on-device OCR fallback: Tesseract language data (pinned) + engine
│   │   │   └── llm/                  # clients, prompts, extraction, trace, retries + fallbacks (retry.dart, ai_chain.dart), model lists
│   │   ├── cook/             # cook mode: timers, scaling, metric/US units
│   │   ├── plan/             # meal plan: slots, week dates, providers
│   │   ├── grocery/          # grocery list: name matching, aisles, merging, pantry staples
│   │   ├── cookbooks/        # smart cookbook rules, sort and filters, cookbook providers
│   │   ├── discover/         # Discover: taste profile, queries, filters, search cache + thumbnails
│   │   ├── nutrition/        # nutrition estimates: USDA table, matching, grams, AI shortlist, plan totals
│   │   ├── settings/         # AI provider settings + secure key store
│   │   ├── backup/           # .sousbro backup format, export/restore, automatic backup (worker + rotation)
│   │   ├── update/           # in-app updates: GitHub releases, version compare, ABI pick, verified download
│   │   ├── theme/            # brand tokens
│   │   └── ui/               # screens
│   └── test/
│       └── fixtures/         # synthetic pages, golden JSON, ingredient_cases.json (see docs/testing.md)
├── branding/                 # official logo + icons (Buddy Toque), see Branding
├── docs/                     # BACKLOG.md, testing.md
├── scripts/release.sh        # signed release: bump, build, cert check, SHA256SUMS.txt, tag, gh release
├── scripts/nutrition/        # build_nutrition.py + foods.txt -> app/assets/nutrition/foods.json (USDA FDC)
└── CLAUDE.md
```

## Stack

- Flutter (stable channel), Dart 3, null-safety
- State: Riverpod
- Local DB: drift (SQLite) with FTS5 for search. The device DB is the source of truth.
- HTTP: dio (pages and AI provider)
- HTML parsing: `html`
- Secrets: `flutter_secure_storage` (API keys). Non-secret settings (provider, model): `shared_preferences`.
- Share intent: a plain Kotlin activity (`ShareImportActivity.kt`), no plugin
- Screen wake for cook mode: wakelock_plus
- Backups: `archive` (zip); automatic backups run in WorkManager (`androidx.work:work-runtime`, `BackupWorker.kt`); files through SAF (`FilesBridge.kt`), no plugin
- Home-screen widget: home_widget
- Accent "Wallpaper colours" (Material You, Android 12+): dynamic_color
- Video: youtubedl-android (`io.github.junkfood02.youtubedl-android:library`, pinned in `android/app/build.gradle.kts`) behind a Kotlin platform channel (`VideoBridge.kt`); Gemini's native API reads the audio or a public YouTube URL
- Lint: `flutter analyze` (flutter_lints). Tests: `flutter test` with mocktail and mocked dio.

## Branding (use these assets, never redraw)

The official logo is **Buddy Toque**: a smiling chef hat on a tomato rounded square. All assets are in `branding/`, and `branding/README.md` lists every file.

- **App icon and splash:** generate them with `flutter_launcher_icons` and `flutter_native_splash`, using the config in `branding/README.md` (sources: `branding/png/mark-1024.png`, `branding/ios/AppIcon-1024.png`, `branding/android/mipmap-xxxhdpi/ic_launcher_foreground.png` + `ic_launcher_monochrome.png`, `branding/android/drawable-xxxhdpi/splash_icon.png`). Adaptive icon background `#F2542D`.
- **In-app logo:** use `flutter_svg` with `branding/svg/mark.svg` (icon), `svg/wordmark.svg` or `svg/wordmark-dark.svg` (name), and `svg/lockup-horizontal*.svg` (headers, About screen). Copy the ones you need into `app/assets/branding/` and register them in `pubspec.yaml`.
- **Web/PWA:** use `branding/web/` (favicon.ico, favicon.svg, icon-192/512, icon-maskable-512, apple-touch-icon).
- **README and store listings:** use `branding/svg/lockup-horizontal.svg` and `branding/store/*`.
- **Theme tokens:** these come from `branding/tokens.json`. Define them once in `app/lib/theme/brand.dart` and reference them everywhere:
  - Tomato `#F2542D` (primary), Tomato-on-dark `#FF7A55`, Charcoal `#1E1B18` (text, dark background), Cream `#FFF8EE` (light background), Herb `#23744A` (success, tags).
  - Fonts: Bricolage Grotesque 800 for headings and display, Inter 400/500/600 for UI. Bundle both via `google_fonts` or as assets (both are OFL).
- Never redraw, recolour, stretch or invent logos or icons. If an asset is missing, ask me instead of making one.
- Small text in Tomato on Cream or white fails contrast. Use Charcoal for body text and Tomato only for large text, buttons and accents.


## Core data model

The Recipe JSON is the app's import, export and backup format (`app/lib/data/recipe.dart`). Keep it compatible with schema.org `Recipe` where possible.

```
Recipe {
  id: uuid, title, description?, servings: number?, prep_min?, cook_min?, total_min?,
  ingredient_groups: [{ name?, items: [{ raw, quantity?, quantity_max?, unit?, item, note? }] }],
  steps: [{ text, timer_sec? }],
  tags: [], cuisine?, meal_type?, diet: [],
  nutrition?: { kcal?, protein_g?, carbs_g?, fat_g? },
  image_url?, source_url?, source_author?, source_platform?,
  language?, notes?, created_at, updated_at, deleted_at?
}
```

- Always keep `raw` on each ingredient so a bad parse never loses data. If parsing fails, `item` = `raw` and the other fields stay empty.
- Ranges use `quantity_max`: "2-3 cloves garlic" is `quantity: 2, quantity_max: 3, unit: "clove"`.
- Units are canonical names: metric (`g`, `ml`, ...), US (`cup`, `tbsp`, `oz`, ...) and Indian kitchen measures (`katori`, `pinch`, ...).
- Every import must store `source_url` and the creator handle when known. Never drop attribution. The one exception: Ask Bro's AI-created recipes (`extraction_method: ai_generated`, `source_platform: sousbro-ai`, `source_url` null). They show "AI-created recipe, not tested" until the user edits and saves them after the first save.
- `extraction_method` (`schema` | `llm` | `video` | `ai_generated`) is stored with the recipe. `llm` and `video` mean the app shows a "check this import" hint.
- App-only fields (in backups, never in the Recipe JSON): `favourite` (drift v7, the heart), `diet_mark` (the user's `veg`/`nonveg` choice; null = inferred from ingredients, eggs count as non-veg as per FSSAI, `lib/data/diet_mark.dart`) and `intro` ("About this dish", AI-written, `lib/data/recipe_intro.dart`). Ingredient emoji choices are a table by normalized name (`emoji_overrides`).

## Cookbooks

- Local-only (drift v7: `cookbooks`, `cookbook_recipes`), never in the Recipe JSON. A recipe can be in several; deleting a cookbook (with Undo) never deletes recipes; a purged recipe leaves its cookbooks.
- Cover: a picked photo copied into the image store as `cover-<uuid>` (in backups and shares; unused ones are deleted on app start), else the first added recipe's picture, else the emoji.
- Smart cookbooks (`lib/cookbooks/smart.dart`, read-only, each can be hidden: `hidden_smart_cookbooks`): Favourites, Recently added (30 days), Quick (≤ 30 min), Veg (mark or inferred), AI-created, From Instagram, From YouTube.
- "Save to…" (picker, "Recently added" always on): in the review editor (imports, Ask Bro, the share flow's editor) and as an action on the share flow's "Recipe saved" notification (`/import/<id>?saveTo=1`).
- Sharing one cookbook: a `.sousbro` file with manifest `kind: cookbook` (one cookbook, its live recipes without hearts, their photos, nothing else). Opened from another app (VIEW/SEND content:// URIs, `OpenedFiles.kt` → `/open-file?token=`), it's copied in size-capped, validated like any backup, previewed and merged only after Import. A full backup opened this way is refused (restore it from Settings). A cookbook file is always merged, never replaces, and never touches settings, plan or list; the user's own hearts stay.

## Ingredient emojis and "About this dish"

- Emojis come from an offline map (`lib/grocery/ingredient_emoji.dart`): phrases first, then the item's head noun; anything unsure falls back to its aisle icon, never a guessed emoji. Long-press sets the user's emoji for every recipe.
- The intro prompt (`introSystemPrompt`, `introPromptVersion`) gets the recipe as delimited data only and runs through the AI chain with its cost rules. Any number in the intro must already be in the recipe (else one retry, then fail); a tip with such a number is dropped.

## Discover

- `/discover` (from Ask Bro, and an icon on the home screen that only navigates there): recipe videos the user may like. Settings > Preferences: "Show Discover" (default on; off deletes its cache) and "Discover languages" (en/hi/mr).
- Taste profile (`lib/discover/taste_profile.dart`), built on the phone from live recipes: cuisines, hero ingredients (never pantry basics), meal types, veg share, quick share, languages, plus Ask Bro's diet and avoid list. Never stored or sent; only 3–5 short search terms leave the phone (`buildDiscoverQueries`), never a term on the avoid list or against the diet. Hindi/Marathi versions ("… in hindi") only for languages the user saves at least 2 recipes in, while English is on.
- Search: `VideoBridge.search` → yt-dlp `ytsearchN:<query> --flat-playlist --print "%()j" --verbose`, one JSON line per entry, metadata only, no downloads. It returns a `SearchRun` (exit, stderr tail, first-output and exit times, overall timeout) instead of throwing. Nothing is searched until the screen opens: then automatically when the cache is a day old, or by pull-to-refresh. Order: engine ready ("Preparing video engine…") → once per session, engine freshness (yt-dlp over 30 days old or the weekly check due: update first with auto-update on; with it off, "update needed" and the button) → searches. Socket timeout 20 s; overall 90 s for the session's first search, 45 s after; a timeout is retried once with 40 s. Hard caps: 5 searches per refresh, 15 results each; successful refreshes at least a minute apart and at most 6 a day. Failures never count, and a pull after a failure always runs.
- Honest errors (`DiscoverStatus`): no bridge, engine init, yt-dlp error (classified on its `ERROR:` line only), bot check/429 (`blocked`, never retried with tricks), parse, timeout, and `offline` only after the generate_204 check fails. Each has Details (phases with times, options and command, yt-dlp version, JS runtime and whether it was used, stderr tail) with Copy, "Update video engine" where it may help, and "Search on YouTube" buttons for the queries. Cached results stay. Settings > Diagnostics > "Test Discover search" runs one search (no cache, no rate limit) and shows the same Details.
- Cards are filtered on the phone, no AI: already imported (YouTube id of `source_url`), hidden, longer than `maxVideoMinutes` (Shorts stay), avoid list (title + snippet), diet (title), and a keyword check that it's a recipe. Import queues the normal background import (paste source: "Recipe ready to review", never auto-saved). "Not interested" hides the video and halves its query term's and channel's weight; 3 times mutes them. Feedback is in shared_preferences (`discover_feedback`), not in backups.

## Nutrition estimates

- Offline table `assets/nutrition/foods.json` (~400 foods per 100 g: kcal, protein, carbs, fat, fibre; portion weights; g/ml). Built only by `scripts/nutrition/build_nutrition.py` from the curated `scripts/nutrition/foods.txt` (SR Legacy, Foundation, FNDDS; `~` marks a proxy). Edit foods.txt and regenerate; never hand-edit the asset. Credit USDA FoodData Central (Settings licences).
- Matching (`lib/nutrition/`): the user's choice (long-press → "Nutrition match") → the offline map (names and English/Hindi/Marathi synonyms via `normalizeName`; "boiled"/"cooked" lines prefer cooked foods) → a cached AI pick. Matches are stored by name in `nutrition_matches` (drift v6), never in the Recipe JSON.
- AI matching (default on, Settings): one batched call per recipe through the AI chain with its cost rules, only when the nutrition card is first shown or right after an import, never in bulk. The model gets names and a local shortlist (`nutritionMatchSystemPrompt`, `nutritionMatchPromptVersion`) and may only return a shortlisted id or null; any number or other key is rejected.
- Grams: mass directly, volume × density (katori 150 ml, bowl/glass 250 ml, spoon = tbsp), pieces by size; ranges use the lower bound; pinch/dash/drop = 0 and "to taste"/"for frying" lines are left out of the coverage, as are foods not eaten (`removed=` in foods.txt: tea leaves always, bay leaf/cinnamon/star anise/cloves when the line says "whole"). Always labelled "Estimate · based on X of Y ingredients"; under 50% coverage show "Not enough data", never a number. No targets, goals or judgemental colours.

## Import pipeline (on device)

Every import, shared or pasted, runs in one place: `ImportForegroundService.kt`, a `dataSync` foreground service that owns a headless Flutter engine (`importWorkerMain`, `lib/import/worker/`).

- **Worker and queue.** The worker holds the one `ImportService` and an `ImportQueue` that runs imports one at a time, first in, first out. The service shows "Importing recipe…" with the stage and Cancel, and holds a partial wake lock per import (15 min cap, always released), so switching apps or locking the screen doesn't stop it. One import may take at most 12 minutes, retries and fallbacks included (`importTimeLimit`).
- **Share flow.** `ShareImportActivity` has no window (`Theme.NoDisplay`): it finds the link, queues it, shows a Toast and finishes at once. Shared recipes are saved right away; the notification "Recipe saved, tap to review" opens the editor. Failures: "Import failed", which opens the error with Details.
- **Paste flow.** The app queues the link through `BackgroundImport` and follows its progress events. Pasted recipes are not saved until the user presses Save in review.
- **Inbox and Imports screen.** Every import has an inbox entry (`import_inbox.dart`, JSON files in app storage) with its status: queued, running (stage, e.g. "Google is busy, retrying (2/3)…"), done or failed. The Imports screen (`/imports`, a badge on the home screen) lists them with Cancel, Retry, View details and Open recipe. Saved imports stay listed for 24 h; drafts and failures for 7 days. `/import/<id>` (from the notification or the paste flow) shows the review editor or the error. A retry keeps the import's id, so it reuses the clip kept from the failed try.
- **Settings.** Each engine caches shared_preferences, so anything that decides an import re-reads from disk (`AiSettingsStore.loadFresh`). Settings saved in the app apply to the very next import.
- **Details.** Every failure's Details start with a header (entry point, provider and model, video reading, URL, caption length with its first and last 80 characters, route) and always end with "AI calls:", listing each call or "no AI calls made" (`ImportLog` in `llm/trace.dart`).

`ImportService.start(url, source:)` returns an `ImportRun` with a stream of `ImportState`s (starting, in progress with a stage, succeeded, failed, cancelled). Cancel really stops the work.

An import ends in one of four results:

- **ok:** a Recipe plus `extraction_method`.
- **needs_ai_key:** the page has no recipe data (or it's a video) and no API key is set. The app says "Add a free API key in Settings" and links to aistudio.google.com.
- **blocked:** the site refused the phone (HTTP 401/402/403/429, a bot-protection challenge or a bot-wall page). Say so honestly. Never retry with tricks.
- **failed:** with a reason: invalid link, site unreachable or timed out, HTTP error, not an HTML page, page too large (5 MB cap), no recipe found, or an AI error (with the provider's message).

Rules:

1. Route by input type: web URL, social video URL, image, or text. Clean share links first (strip tracking params like `utm_*`, `igsh`, `si`, `fbclid`).
2. Try the cheapest path first: schema.org data (JSON-LD, then microdata) before the LLM, and caption before transcription.
3. The LLM must return strict JSON matching the draft shape. Validate it, retry once with the validation error, then fail cleanly. Page text goes between injection-safe delimiters, and ingredient lines must be found in the page text (grounding check). The LLM only copies ingredient lines: quantities and units always come from `ingredients.dart`.
4. Prompts live in `lib/import/llm/prompts.dart`. Change them deliberately and bump `promptVersion`.
5. Every import ends on an editable review screen in the app. Never auto-save without letting the user fix it. The share sheet is the one exception: it saves right away, and its notification opens the same editor ("check this import" stays until the user reviews).
6. Video import uses youtubedl-android. It breaks often, so its version is pinned in one place (`youtubedlAndroidVersion`), yt-dlp self-updates weekly (Settings toggle, on by default), and every path falls back to the caption. Order: caption with ingredients → caption only; YouTube on Gemini → the URL; clips up to 5 min → the highest-resolution video-only stream ≤480p (else the smallest above) plus the smallest audio-only stream (two parts, no merging), or the muxed file chosen the same way, so Gemini reads on-screen text and speech (MEDIUM resolution up to 3 min, else LOW, 1 fps); longer videos or failed clips → audio only. If yt-dlp gives no length, it's probed after the download (`probeDuration`). Media goes to Gemini's native API (inline up to 10 MB total, Files API above, deleted right after). Every AI call is traced for Details with URLs cut to host + path and never the key or media bytes. When no model can read the video: on-device OCR (Tesseract via tesseract4android, eng+hin+mar, ~1 frame/s up to 60, near-duplicates skipped) → caption + OCR text to any text model; then the caption alone. A custom provider gets text only.
7. Retries and fallbacks (`retry.dart`, `ai_chain.dart`). Each model gets up to 3 tries on 429/500/503/504, timeouts and dropped connections (waits 2 s, 5 s, 12 s ±20%, or the provider's Retry-After up to 60 s); a used-up daily quota and other errors aren't retried. Then Gemini's fallback models (Settings; default `gemini-flash-latest`, `gemini-flash-lite-latest`, only those the key has), then the other providers with a stored key in Settings > Fallback order. Every attempt (provider, model, result) is in Details. **Cost safety:** a fallback never uses a paid model automatically. OpenRouter fallbacks must end in `:free` or have zero prompt and completion price in its models list; a custom provider is never a fallback. "Allow paid models in fallbacks" (default off) changes this. The selected provider's own model is always used as set, and Gemini with the user's key counts as free. OpenRouter video: base64 clips only to Gemini on Vertex, YouTube links only to AI Studio (`provider.only`).
8. No Instagram login: SousBro never signs in to Instagram. A restricted reel (login wall, private, age) ends as `blocked` with "This reel is restricted by Instagram and can't be imported. Try pasting the recipe text instead." Never hardcode credentials or commit cookies.

## Meal plan and grocery list

- Local-only (drift v4+: `meal_plan_entries`, `grocery_items`, `aisle_overrides`), never in the Recipe JSON. Pantry staples are a shared_preferences setting.
- A plan entry's `servings` scales its recipe; for a recipe without servings it is a multiplier (`entryFactor`).
- Entries of a soft-deleted recipe are hidden (Undo restores them) and go with the recipe when it's purged.
- Regenerating the list replaces generated items, keeps manual ones, and keeps ticks of items still on the list (same normalized name + aisle).

## Deleting recipes

- SousBro is standalone only: there is no sync. The device DB is the only copy.
- Delete is a soft delete: it sets `deleted_at` (a tombstone) and the app offers Undo. Deleted recipes are hidden everywhere.
- On app start, tombstones older than 30 days are purged for good, together with their local image files (`purgeTombstones` in `lib/data/image_store.dart`).

## Backup and restore

- One `.sousbro` file (a zip): `manifest.json` (format, app version, DB schema version, created_at, counts), one JSON file per kind of data (recipes with tombstones and app fields, translations, meal plan, grocery list, aisle overrides, allowlisted settings) and `images/` (local photos). Format: `lib/backup/backup_format.dart`.
- Format 2 added `diet_mark`, `intro` and `emoji_overrides.json`; format 3 added `nutrition_matches.json` (merge: newer `updated_at` wins); format 5 added `cookbooks.json`, `cookbook_recipes.json`, `favourite` and manifest `kind` (`full` | `cookbook`). All older formats still restore.
- **Never secrets.** Settings come from an allowlist of non-secret shared_preferences keys (`backupSettingKeys`); a custom base URL with credentials or a query is dropped; `lib/backup/` never touches secure storage. Tests enforce this.
- Restore validates everything before writing: foreign or damaged files and newer schema/format versions are refused; older ones are migrated (`migrateBackupFiles`). Merge: by id, the newer `updated_at` wins (ties keep the phone's copy); local-only data stays. Replace all: a safety backup in app storage first (last 3 kept).
- When the DB schema changes, add a step to `migrateBackupFiles` and a test for the older backup.
- Automatic backup (default off): a persisted SAF folder, daily or weekly via WorkManager, keeps the last N (default 5) and touches only files named `SousBro-backup-YYYY-MM-DD.sousbro`. Settings warns when the last backup is older than 14 days or never happened.

## App updates

- Checks GitHub Releases (pre-releases included): automatically at most once a day on app start (Settings toggle, default on, no network call when off) and with "Check now".
- Downloads the APK for the device ABI and `SHA256SUMS.txt` (a release without it is refused), resumes or retries a dropped download, verifies the SHA-256, then the signing certificate against the installed app's (`UpdateBridge.kt`). Any mismatch deletes the file. Install goes through PackageInstaller and Android always asks the user; never silent. Downloads are deleted once installed or after 24 h.
- Releases are made with `scripts/release.sh` only (see CONTRIBUTING.md).

## Roadmap (current phase first)

- **Phase 0 – On-device import (now):** web importer, ingredient parser and LLM fallback ported to Dart; AI provider settings with your own key; video import (youtubedl-android + Gemini audio). Next: image and text import.
- **Phase 1 – MVP app:** review/edit screen (done), backup/restore and in-app updates (done), cookbooks (done), recipe view, tags, search, scaler, metric/US toggle, cook mode with timers.
- **Phase 2 – Plan:** meal planner (done: week view, slots, per-entry servings), merged grocery list (done: by aisle, Hindi/Marathi names, pantry staples, plain-text share), household sharing, widget.
- **Discover (done, asked for outside the phases):** recipe videos from the taste profile, see Discover.
- **Phase 3 – Polish:** iOS and desktop builds, translation on import, nutrition (estimates done), "Ask AI" recipe edits, Mealie/Tandoor/Paprika import and export, fully local AI mode.

Don't build features from later phases unless asked.

## Commands

```bash
cd app
flutter pub get
dart run build_runner build --delete-conflicting-outputs   # drift/riverpod codegen
flutter run
flutter test
flutter analyze

# split arm64 debug APK for manual install
flutter build apk --debug --split-per-abi --target-platform android-arm64
# -> build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk
adb install -r build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk
```

## Conventions

- Small, focused changes. One feature or fix per commit, using Conventional Commits (`feat:`, `fix:`, `chore:`).
- Write or update tests with every importer change. Use fixtures in `app/test/fixtures/` and mocked dio, and never hit live sites in tests.
- Fixtures are synthetic: invented recipes on invented `.example` sites. Never commit pages, captions or metadata copied from real sites. Golden files are regenerated with `UPDATE_GOLDENS=1` (see docs/testing.md).
- No secrets in code. API keys come from the user at runtime and live only in `flutter_secure_storage`.
- Keep imports self-contained. Temp media lives in the app's cache dir and is deleted after every import. One exception: a failed import keeps its downloads for 1 hour (`retainedClipTtl`) so Retry doesn't download again.
- Don't leave stray `.bak`, temp or scratch files in the repo. Clean them up before finishing a task.
- Prefer boring, well-maintained libraries. Ask before adding a new dependency.
- License: GPL-3.0-or-later (required by youtubedl-android, GPLv3). New dependencies must be GPLv3-compatible. No per-file license headers; add an SPDX line only where tooling needs one.

## Working with Claude Code

- I'm on a usage-limited plan, so keep sessions efficient. Read only the files you need, avoid re-reading large files, and don't run long exploratory loops.
- Before a multi-file change, give a short plan (3–6 bullets) and wait for my OK.
- Explain setup and config steps in small chunks, one at a time.
- After finishing a task, give a 1–3 line summary of what changed and how to test it.
- If something is ambiguous (data model changes, new deps, phase scope), ask instead of guessing.

## Legal and ethics guardrails

- Personal, on-device use is the default. Don't build a public feed or recipe-sharing network out of imported content.
- Always show the source link and creator on the recipe page.
- Fetches only happen when the user asks, one page at a time, like a browser. No background crawling, and never bypass bot protection or paywalls.
- The app is GPL-3.0-or-later. Keep LICENSE intact and don't add code under GPL-incompatible licenses.
