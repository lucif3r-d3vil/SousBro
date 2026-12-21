# Backlog

Not scheduled yet. Move an item into a phase (CLAUDE.md "Roadmap") when it's picked up.

## Next

- **Image and text import:** share a photo or pasted text of a recipe (Phase 0).

## Later (Phase 1 and 2)

- Tag filters (cookbooks and the veg/time/cuisine/source filters are done).

## Dropped

- **F-Droid:** not planned. Releases ship as signed APKs on GitHub, with in-app updates.
- **Instagram login:** no in-app sign-in. Restricted reels end as `blocked` with "This reel is
  restricted by Instagram and can't be imported. Try pasting the recipe text instead."

- **Sync:** SousBro is standalone only. Deleted recipes are tombstoned for 30 days, then purged on app start.

SousBro no longer has a server (see CLAUDE.md "Architecture"), and the old Python server was removed
from the repo (see docs/testing.md "History"). Server-only items were dropped with it: job
cancellation over HTTP, server-side error codes, and resending blocked pages to the server.
