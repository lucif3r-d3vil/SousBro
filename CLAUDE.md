# SousBro

SousBro is a free, open-source recipe saver. Share a link (Instagram reel, TikTok, YouTube, a food blog), a photo or some text, and SousBro turns it into a clean, structured recipe. You can then organize it, scale it, cook from it, plan meals and build grocery lists.

It's an open alternative to RecipeBro, with three key differences:
- **No import limits.** It's self-hosted, or you bring your own AI key.
- **Local AI option.** Ollama, faster-whisper and OCR work with zero cloud.
- **Android-first, offline-first, open formats.** No lock-in.

## Repo layout (monorepo)

```
sousbro/
├── app/                 # Flutter client (Android first, then iOS/desktop/web)
├── server/              # Python: import service + optional sync API
│   ├── sousbro/
│   │   ├── api/         # FastAPI routers
│   │   ├── importers/   # web.py, video.py, image.py, text.py
│   │   ├── llm/         # provider abstraction (OpenAI-compatible)
│   │   ├── schema/      # Pydantic models: Recipe, Ingredient, Step
│   │   ├── postprocess/ # ingredient parsing, units, nutrition, cover image
│   │   ├── sync/        # sync endpoints + models
│   │   └── worker.py    # background jobs
│   └── tests/
│       └── fixtures/    # saved HTML, captions, transcripts, images
├── branding/            # official logo + icons (Buddy Toque) — see Branding
├── deploy/              # docker-compose.yml, .env.example
├── docs/
└── CLAUDE.md
```

## Stack

**Client (`app/`)**
- Flutter (stable channel), Dart 3, null-safety
- State: Riverpod
- Local DB: drift (SQLite) with FTS5 for search. The device DB is the source of truth.
- HTTP: dio
- Share intent: receive_sharing_intent (URLs, text, images)
- Screen wake for cook mode: wakelock_plus
- Home-screen widget: home_widget

**Server (`server/`)**
- Python 3.12, FastAPI, Pydantic v2
- Jobs: RQ + Redis. Keep it simple and don't use Celery unless it's needed.
- DB: SQLite for single-user, Postgres for households, via SQLAlchemy 2 + Alembic
- Web import: httpx → `recipe-scrapers` (`scrape_html`) → LLM fallback on the cleaned main text
- Video import: `yt-dlp` (video, caption, comments where possible) → caption check → `faster-whisper` transcript + `ffmpeg` frames → LLM
- Image import: vision LLM, or Tesseract/PaddleOCR + text LLM in offline mode
- LLM: any OpenAI-compatible endpoint (Ollama, OpenRouter, Gemini, OpenAI), set by env vars
- Lint/format: ruff. Types: mypy (strict on `schema/` and `llm/`). Tests: pytest.

## Branding (use these assets, never redraw)

The official logo is **Buddy Toque**: a smiling chef hat on a tomato rounded square. All assets are in `branding/`, and `branding/README.md` lists every file.

- **App icon and splash:** generate them with `flutter_launcher_icons` and `flutter_native_splash`, using the config in `branding/README.md` (sources: `branding/png/mark-1024.png`, `branding/ios/AppIcon-1024.png`, `branding/android/mipmap-xxxhdpi/ic_launcher_foreground.png` + `ic_launcher_monochrome.png`, `branding/android/drawable-xxxhdpi/splash_icon.png`). Adaptive icon background `#F2542D`.
- **In-app logo:** use `flutter_svg` with `branding/svg/mark.svg` (icon), `svg/wordmark.svg` or `svg/wordmark-dark.svg` (name), and `svg/lockup-horizontal*.svg` (headers, About screen). Copy the ones you need into `app/assets/branding/` and register them in `pubspec.yaml`.
- **Web/PWA and server UI:** use `branding/web/` (favicon.ico, favicon.svg, icon-192/512, icon-maskable-512, apple-touch-icon).
- **README and store listings:** use `branding/svg/lockup-horizontal.svg` and `branding/store/*`.
- **Theme tokens:** these come from `branding/tokens.json`. Define them once in `app/lib/theme/brand.dart` and reference them everywhere:
  - Tomato `#F2542D` (primary), Tomato-on-dark `#FF7A55`, Charcoal `#1E1B18` (text, dark background), Cream `#FFF8EE` (light background), Herb `#23744A` (success, tags).
  - Fonts: Bricolage Grotesque 800 for headings and display, Inter 400/500/600 for UI. Bundle both via `google_fonts` or as assets (both are OFL).
- Never redraw, recolour, stretch or invent logos or icons. If an asset is missing, ask me instead of making one.
- Small text in Tomato on Cream or white fails contrast. Use Charcoal for body text and Tomato only for large text, buttons and accents.

## Core data model (shared contract)

The Recipe JSON is the contract between server and app. Keep it compatible with schema.org `Recipe` where possible.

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
- Every import must store `source_url` and the creator handle when known. Never drop attribution.

`POST /import` queues a job and returns 202 `{ job_id }`. `GET /jobs/{id}` returns
`{ job_id, status: "queued"|"running"|"done"|"failed", progress?, result?, error?: { code, detail } }`.
Jobs time out after 5 min and results expire after 24h. `POST /import?sync=true` runs inline and returns the result with HTTP 200.

Import results (the job's `result`, or the `sync=true` body) have a `status`:

```
{ status: "ok", recipe: Recipe, extraction_method: "schema" | "llm" | "video" }
{ status: "needs_llm_fallback", source_url, reason }
{ status: "blocked", source_url, http_status?, reason }
```

- `extraction_method: "llm"` or `"video"` means the app shows a "check this import" hint.
- `blocked` means the site refused the server. The app can fetch the page itself and resend `{ url, html }`.
- Errors: 400 invalid URL, 403 robots.txt disallows, 413 HTML too large, 500 import error (e.g. an unknown yt-dlp failure, with its detail), 502 network error or timeout, 503 Redis down. A failed job reports the same codes in `error.code`. Login, private, age and audience restrictions on videos are a `blocked` result, not an error.

## Import pipeline rules

1. Route by input type: web URL, social video URL, image, or text.
2. Try the cheapest path first: structured data before LLM, and caption before transcription.
3. The LLM must return strict JSON matching the Pydantic schema. Validate it, retry once with the validation error, then fail cleanly.
4. Imports are async jobs. The API returns a job id right away, and the app polls for the result or gets it pushed.
5. Every import ends on an editable review screen in the app. Never auto-save without letting the user fix it.
6. yt-dlp breaks often. Pin its version in one place, make it easy to upgrade, and always fall back to caption-only or manual paste.
7. Instagram needs user-supplied cookies (`cookies.txt`). Never hardcode credentials or commit cookies.

## Sync (Phase 2)

- Offline-first: the app writes locally first, keeps a change log, and pushes when online.
- Use `updated_at` and `deleted_at` tombstones, with last-write-wins per record to start.
- The server is optional. The app must work fully with just the import service, or with none at all (manual entry).

## Roadmap (current phase first)

- **Phase 0 – Import service:** web, video, image and text importers; LLM provider config; JSON output; optional push to Mealie; an accuracy test set of about 50 real links.
- **Phase 1 – MVP app:** share-sheet import, review/edit, recipe view, cookbooks, tags, search, scaler, metric/US toggle, cook mode with timers, offline storage.
- **Phase 2 – Plan and sync:** meal planner, merged grocery list (by aisle or recipe), sync server, household sharing, widget.
- **Phase 3 – Polish:** iOS and desktop builds, translation on import, nutrition, "Ask AI" recipe edits, Mealie/Tandoor/Paprika import and export, F-Droid release, fully local mode.

Don't build features from later phases unless asked.

## Commands

```bash
# server
cd server && uv sync               # install deps
uv run uvicorn sousbro.api.main:app --reload
uv run python -m sousbro.worker    # background jobs (needs redis)
uv run pytest                      # tests
uv run ruff check . && uv run ruff format .

# app
cd app && flutter pub get
dart run build_runner build --delete-conflicting-outputs   # drift/riverpod codegen
flutter run
flutter test
flutter analyze

# full stack
cd deploy && docker compose up -d --build
```

## Conventions

- Small, focused changes. One feature or fix per commit, using Conventional Commits (`feat:`, `fix:`, `chore:`).
- Write or update tests with every importer change. Use saved fixtures in `tests/fixtures/` and never hit live sites in tests.
- No secrets in code. Config comes from env vars, and `deploy/.env.example` documents every one.
- Keep the server stateless apart from the DB and Redis. Temp media lives in a tmp dir that is cleaned up after every job.
- Don't leave stray `.bak`, temp or scratch files in the repo. Clean them up before finishing a task.
- Prefer boring, well-maintained libraries. Ask before adding a new dependency.
- License: MIT (decision pending; AGPL-3.0 is still under consideration).

## Working with Claude Code

- I'm on a usage-limited plan, so keep sessions efficient. Read only the files you need, avoid re-reading large files, and don't run long exploratory loops.
- Before a multi-file change, give a short plan (3–6 bullets) and wait for my OK.
- Explain setup and config steps in small chunks, one at a time.
- After finishing a task, give a 1–3 line summary of what changed and how to test it.
- If something is ambiguous (data model changes, new deps, phase scope), ask instead of guessing.

## Legal and ethics guardrails

- Self-hosted, personal use is the default. Don't build a public feed or recipe-sharing network out of imported content.
- Always show the source link and creator on the recipe page.
- Respect robots.txt and rate-limit web fetches. Never try to bypass bot protection or paywalls.
