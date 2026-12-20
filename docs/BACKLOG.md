# Backlog

Not scheduled yet. Move an item into a phase (CLAUDE.md "Roadmap") when it's picked up.

## Next

- **Import review screen:** an "ok" import is currently saved and opened directly. CLAUDE.md says every
  import ends on an editable review screen; add it with the editing slice (Phase 1).
- **Instagram login:** a WebView sign-in with the user's own account, so login-walled reels and
  posts can be read. Until then they end as `blocked` with "Instagram login is coming soon".
- **Image and text import:** share a photo or pasted text of a recipe (Phase 0).
- **Release builds:** a signing config, versioned APKs on GitHub Releases.
- **F-Droid:** build recipe with `--dart-define=SOUSBRO_FDROID=true` (yt-dlp auto-update off by
  default; F-Droid will likely flag NonFreeNet for the GitHub update check, as it does for Seal).

## Later (Phase 1 and 2)

- Recipe editing, cookbooks, tags, search, scaler, metric/US toggle.
- Cook mode with timers and the screen kept on.
- Meal planner and a merged grocery list.
- Optional sync through storage the user owns.

## Dropped

SousBro no longer has a server (see CLAUDE.md "Architecture"), and the old Python server was removed
from the repo (see docs/testing.md "History"). Server-only items were dropped with it: job
cancellation over HTTP, server-side error codes, and resending blocked pages to the server.
