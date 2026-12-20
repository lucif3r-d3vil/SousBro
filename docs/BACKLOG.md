# Backlog

Not scheduled yet. Move an item into a phase when it's picked up.

## App

- Import review screen: an "ok" import is currently saved and opened directly. CLAUDE.md says every
  import ends on an editable review screen; add it with the editing slice (Phase 1).

## Dropped (server)

SousBro no longer has a server (see CLAUDE.md "Architecture"). Kept for the record:

- `DELETE /jobs/{id}` to cancel a queued or running import job. Imports now run in the app, and
  Cancel stops them.
- Web importer: give `FetchError` (502) its own codes for HTTP 4xx answers, non-HTML pages and
  oversized pages. The Dart port reports each of these as its own failure reason.
- `blocked` imports: fetch the page on the phone and resend `{ url, html }` to `POST /import`. The
  phone fetches every page itself now.
