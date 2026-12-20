<p align="center">
  <img src="branding/svg/lockup-horizontal.svg" alt="SousBro" width="420">
</p>

**SousBro** is a free, open-source recipe saver. Share a link, a photo or some text, and SousBro turns it into a clean, structured recipe you can organize, scale and cook from.

- **No import limits:** self-host it or bring your own AI key.
- **Local AI option:** Ollama, faster-whisper and OCR with zero cloud.
- **Android-first, offline-first, open formats:** no lock-in.

> **Status:** early development (Phase 0: import service). The web importer works today.

## Repo layout

| Folder | What |
|---|---|
| `server/` | Python import service (FastAPI) |
| `app/` | Flutter client (coming in Phase 1) |
| `deploy/` | Docker Compose and env config |
| `docs/` | Documentation |
| `branding/` | Official logo and icons |

## Quick start (server)

```bash
cd server
uv sync
uv run uvicorn sousbro.api.main:app --reload
```

```bash
curl -X POST localhost:8000/import \
  -H 'content-type: application/json' \
  -d '{"url": "https://www.loveandlemons.com/hummus-recipe/"}'
```

The response is always HTTP 200 with a `status`:

- `ok`: `{"status": "ok", "recipe": {...}}`
- `needs_llm_fallback`: the page has no structured recipe data.
- `blocked`: the site refused the server (401/402/403/429 or a bot wall). The client can fetch the page itself and send `{"url": ..., "html": ...}`; then the server skips the fetch and only maps the HTML (max 5 MB).

Errors: 400 invalid URL, 403 robots.txt disallows, 413 HTML too large, 502 network error or timeout.

Recipes come from schema.org data when the page has it (`"extraction_method": "schema"`). Otherwise, if an LLM is configured, the page's main text is sent to it (`"extraction_method": "llm"`; the app shows a "check this import" hint). The LLM only copies ingredient lines; quantities and units come from SousBro's own deterministic parser, and lines that aren't in the page are rejected.

## LLM fallback (optional)

Any OpenAI-compatible API works: Ollama, OpenRouter, Gemini or OpenAI. Set these env vars (see `deploy/.env.example`):

| Variable | Example | |
|---|---|---|
| `SOUSBRO_LLM_BASE_URL` | `http://localhost:11434/v1` | required to enable |
| `SOUSBRO_LLM_MODEL` | `qwen2.5:7b` | required to enable |
| `SOUSBRO_LLM_API_KEY` | | optional for Ollama |
| `SOUSBRO_LLM_TIMEOUT` | `60` | seconds |

Without them, SousBro works as before and returns `needs_llm_fallback` for pages without structured data.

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
