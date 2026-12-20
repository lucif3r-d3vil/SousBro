<p align="center">
  <img src="branding/svg/lockup-horizontal.svg" alt="SousBro" width="420">
</p>

**SousBro** is a free, open-source recipe saver. Share a link, a photo or some text, and SousBro turns it into a clean, structured recipe you can organize, scale and cook from.

- **No import limits:** self-host it or bring your own AI key.
- **Local AI option:** Ollama, faster-whisper and OCR with zero cloud.
- **Android-first, offline-first, open formats:** no lock-in.

> **Status:** early development (Phase 0: import service). Web and video (YouTube, Instagram, TikTok, Facebook) import work today.

## Repo layout

| Folder | What |
|---|---|
| `server/` | Python import service (FastAPI) |
| `app/` | Flutter client (coming in Phase 1) |
| `deploy/` | Docker Compose and env config |
| `docs/` | Documentation |
| `branding/` | Official logo and icons |

## Quick start (server)

With Docker (API + worker + Redis):

```bash
cd deploy
cp .env.example .env    # fill in the LLM settings; video import needs them
docker compose up -d --build
```

Or locally, for development (needs a Redis on `localhost:6379` for the job queue):

```bash
cd server
uv sync
uv run uvicorn sousbro.api.main:app --reload
uv run python -m sousbro.worker      # in a second terminal
```

### Import API

Imports run as background jobs. `POST /import` returns **202** with a job id right away:

```bash
curl -X POST localhost:8000/import \
  -H 'content-type: application/json' \
  -d '{"url": "https://www.loveandlemons.com/hummus-recipe/"}'
# {"job_id": "8c0f..."}

curl localhost:8000/jobs/8c0f...
# {"job_id": "8c0f...", "status": "done", "progress": "done", "result": {...}, "error": null}
```

- `status` is `queued`, `running`, `done` or `failed`. `progress` is a short human-readable step ("downloading audio", "transcribing audio"...).
- Jobs time out after 5 minutes. Results expire after 24 hours (then `GET /jobs/{id}` is 404).
- A `failed` job has `error: {code, detail}`, where `code` means the same as the HTTP errors below.
- `POST /import?sync=true` skips the queue, runs the import inline and returns the result itself with HTTP 200 (handy for curl and tests; no Redis needed).

The import result (`result`, or the `sync=true` body) always has a `status`:

- `ok`: `{"status": "ok", "recipe": {...}, "extraction_method": "schema" | "llm" | "video"}`
- `needs_llm_fallback`: no recipe could be extracted automatically (no structured data and no LLM, video too long, etc.). `reason` says why.
- `blocked`: the site refused the server (401/402/403/429, a bot wall, or a video that needs a login). For web pages the client can fetch the page itself and send `{"url": ..., "html": ...}`; then the server skips the fetch and only maps the HTML (max 5 MB).

Errors: 400 invalid URL, 403 robots.txt disallows, 413 HTML too large, 502 network error or timeout, 503 job queue (Redis) unavailable.

Recipes come from schema.org data when the page has it (`"extraction_method": "schema"`). Otherwise, if an LLM is configured, the page's main text is sent to it (`"extraction_method": "llm"`; the app shows a "check this import" hint). The LLM only copies ingredient lines; quantities and units come from SousBro's own deterministic parser, and lines that aren't in the page are rejected.

### Video import

YouTube (incl. Shorts), Instagram reels/posts, TikTok and Facebook video links go to the video importer (`"extraction_method": "video"`, also shown with the "check this import" hint). It needs the LLM settings below.

1. yt-dlp reads the metadata: title, caption, uploader, thumbnail. Nothing is downloaded yet.
2. If the caption already lists the ingredients (3+ lines with quantities or units), only the caption goes to the LLM.
3. Otherwise the audio is downloaded into a temp dir (deleted after the job), transcribed with faster-whisper on CPU, and caption + transcript go to the LLM. If download or transcription fails, SousBro falls back to the caption alone.

| Variable | Default | |
|---|---|---|
| `SOUSBRO_WHISPER_MODEL` | `small` | `tiny`/`base`/`small`/`medium`; downloaded on first use |
| `SOUSBRO_MAX_VIDEO_MIN` | `15` | longer videos are refused unless the caption lists the ingredients |
| `SOUSBRO_YTDLP_COOKIES` | | path to a `cookies.txt`, needed for most Instagram videos |

Instagram usually requires a login. Without cookies those imports return `blocked`, with a reason that explains the cookies option. Export `cookies.txt` from a browser where you are logged in and set `SOUSBRO_YTDLP_COOKIES` (in Docker, see the commented volume in `deploy/docker-compose.yml`). The file is a login session: keep it private, never commit it (`.gitignore` already excludes `cookies.txt`).

### Upgrading yt-dlp

Platforms change often and break yt-dlp, so its version is pinned in exactly one place: `server/pyproject.toml`. When video imports start failing:

```bash
cd server
uv add 'yt-dlp==<new version>'   # bump the pin (see https://github.com/yt-dlp/yt-dlp/releases)
uv run pytest                    # tests use saved metadata, no network
cd ../deploy && docker compose up -d --build   # rebuild api + worker
```

## Security

`/import` and `/jobs` have **no authentication yet**. Run SousBro only on a trusted LAN, or behind a reverse proxy that adds auth. The default compose file publishes the API on `127.0.0.1` only; change the `ports` line to expose it to your network. Real auth comes with the sync server (Phase 2).

## LLM fallback (optional)

Any OpenAI-compatible API works: Ollama, OpenRouter, Gemini or OpenAI. Set these env vars (see `deploy/.env.example`):

| Variable | Example | |
|---|---|---|
| `SOUSBRO_LLM_BASE_URL` | `http://localhost:11434/v1` | required to enable |
| `SOUSBRO_LLM_MODEL` | `qwen2.5:7b` | required to enable |
| `SOUSBRO_LLM_API_KEY` | | optional for Ollama |
| `SOUSBRO_LLM_TIMEOUT` | `60` | seconds |

Without them, SousBro works as before and returns `needs_llm_fallback` for pages without structured data and for all videos.

## Data model

The Recipe JSON is the contract between server and app (close to schema.org `Recipe`):

```
Recipe {
  id: uuid, title, description?, servings?, prep_min?, cook_min?, total_min?,
  ingredient_groups: [{ name?, items: [{ raw, quantity?, quantity_max?, unit?, item, note? }] }],
  steps: [{ text, timer_sec? }],
  tags: [], cuisine?, meal_type?, diet: [],
  nutrition?: { kcal?, protein_g?, carbs_g?, fat_g? },
  image_url?, source_url?, source_author?, source_platform?,
  language?, notes?, created_at, updated_at, deleted_at?
}
```

- `raw` is the ingredient line exactly as the source wrote it. It is always kept.
- Ranges use `quantity_max`: "2-3 cloves garlic" is `quantity: 2, quantity_max: 3, unit: "clove"`.
- Units are canonical names: metric (`g`, `ml`, ...), US (`cup`, `tbsp`, `oz`, ...) and Indian kitchen measures (`katori`, `pinch`, ...).

## Development

```bash
cd server
uv run pytest
uv run ruff check . && uv run ruff format .
uv run mypy sousbro tests
```

## Ethics

SousBro is meant for self-hosted, personal use. It respects robots.txt, rate-limits fetches, never bypasses bot protection or paywalls, and always keeps the source link and creator.

## License

[MIT](LICENSE)
