# Backlog

Not scheduled yet. Move an item into a phase (CLAUDE.md "Roadmap") when it's picked up.

## Next

- **Image and text import:** share a photo or pasted text of a recipe (Phase 0).
- **F-Droid:** build recipe with `--dart-define=SOUSBRO_FDROID=true` (yt-dlp auto-update off by
  default; F-Droid will likely flag NonFreeNet for the GitHub update check, as it does for Seal).
- **Include translations in export:** translations (`recipe_translations`, schema v3) are kept out
  of the Recipe JSON export for now. Add them as an optional block, keeping the original as is.

## Later (Phase 1 and 2)

- Cookbooks, tag filters.

## Dropped

- **Instagram login:** no in-app sign-in. Restricted reels end as `blocked` with "This reel is
  restricted by Instagram and can't be imported. Try pasting the recipe text instead."

- **Sync:** SousBro is standalone only. Deleted recipes are tombstoned for 30 days, then purged on app start.

SousBro no longer has a server (see CLAUDE.md "Architecture"), and the old Python server was removed
from the repo (see docs/testing.md "History"). Server-only items were dropped with it: job
cancellation over HTTP, server-side error codes, and resending blocked pages to the server.
