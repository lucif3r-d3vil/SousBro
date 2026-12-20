# Backlog

Not scheduled yet. Move an item into a phase when it's picked up.

## Server

- `DELETE /jobs/{id}`: cancel a queued or running import job. The app's Cancel button currently
  only stops polling on the device; the job keeps running and its result expires after 24h.

- Web importer: `FetchError` (502, "couldn't reach that site" in the app) also covers HTTP 4xx
  answers, non-HTML pages and oversized pages. Give those their own result or code so 502 only
  means a network error or timeout.

## App

- Import review screen: an "ok" import is currently saved and opened directly. CLAUDE.md says every
  import ends on an editable review screen; add it with the editing slice (Phase 1).
- `blocked` imports: fetch the page on the phone and resend `{ url, html }` to `POST /import`
  (the server already accepts it).
