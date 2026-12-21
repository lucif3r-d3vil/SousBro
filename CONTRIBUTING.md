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

## Releasing

Releases are published with `scripts/release.sh` only (maintainers). Every release is a GitHub
pre-release, and the in-app updater installs nothing without its `SHA256SUMS.txt`.

```bash
SOUSBRO_KEY_PROPERTIES=/path/to/key.properties scripts/release.sh 0.4.0-beta.1 notes.md
```

The script:

1. Refuses if the working tree is dirty, the tag exists, or `flutter analyze`, `flutter test` or the
   Android unit tests fail.
2. Bumps `app/pubspec.yaml` to the version with the next build number.
3. Builds the signed split APKs (arm64-v8a, armeabi-v7a, x86_64). The key properties file is read
   only by Gradle, never by the script.
4. Checks every APK's signing certificate SHA-256 against the release key's
   (`RELEASE_CERT_SHA256` in the script) and aborts on any mismatch.
5. Writes `SHA256SUMS.txt`, commits `chore: release vX`, tags `vX` and pushes both.
6. Runs `gh release create vX --prerelease` with the APKs and checksums. Without a notes file it
   opens `$EDITOR` first, and aborts on empty notes. It runs `./gradlew --stop` at the end.

You need `gh` signed in and the Android SDK's `apksigner` (build-tools).

## Ground rules

- No server, no accounts, no analytics. Everything runs on the phone.
- API keys live only in secure storage: never in code, logs, errors or exports.
- Fetch only what the user asked for, and never bypass logins, paywalls or bot protection.

By contributing you agree that your contribution is licensed under GPL-3.0-or-later.
