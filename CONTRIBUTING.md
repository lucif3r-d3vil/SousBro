# Contributing

Thanks for helping. SousBro is a small project, so keep changes small too.

## Reporting an import that failed

Use the **Import failed** issue template. Include the link and the text under **Details** on the
error screen. **Never paste your API key**, and remove anything personal from the link first.

## Sending a change

1. Read [CLAUDE.md](CLAUDE.md): it's the project's working agreement (architecture, data model,
   import rules and guardrails), written for people and coding agents alike.
2. Open an issue first for anything bigger than a fix, especially a new dependency or a change to
   the Recipe JSON.
3. One feature or fix per commit, with [Conventional Commits](https://www.conventionalcommits.org)
   (`feat:`, `fix:`, `chore:`, `test:`, `docs:`).
4. Importer changes come with tests. Fixtures must be **synthetic**: invented recipes on invented
   `.example` sites, never pages copied from real sites. See [docs/testing.md](docs/testing.md).
5. Before you push:

   ```bash
   cd app
   dart run build_runner build --delete-conflicting-outputs
   flutter analyze
   flutter test
   ```

## Ground rules

- No server, no accounts, no analytics. Everything runs on the phone.
- API keys live only in secure storage: never in code, logs, errors or exports.
- Fetch only what the user asked for, and never bypass logins, paywalls or bot protection.

By contributing you agree that your contribution is licensed under GPL-3.0-or-later.
