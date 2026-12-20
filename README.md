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
