# SousBro app

Flutter client, Android first. See the root `CLAUDE.md` for the stack and roadmap.

## Setup

```bash
cd app
flutter pub get
dart run build_runner build --delete-conflicting-outputs   # drift codegen (*.g.dart is not committed)
flutter run
flutter test
flutter analyze
```

Icons and splash come from `branding/` via the config in `pubspec.yaml` (copied from
`branding/README.md`). Regenerate with `dart run flutter_launcher_icons` and
`dart run flutter_native_splash:create`. `adaptive_icon_foreground_inset: 0` is the one addition to
the branding config: the brand-pack foreground is already safe-zone sized. Until `ios/` and `web/`
exist, the icon tool fails after the Android step; the Android icons are written before that.

## Fonts

Bricolage Grotesque (700/800) and Inter (400/500/600) are bundled as TTFs in `assets/fonts/`, with
their OFL licenses (shown under Settings → Open-source licenses). The app makes no runtime font
requests.

## Network

The app talks HTTPS only: to the recipe sites you share, your AI provider, and GitHub for yt-dlp
updates. There is no server and no cleartext exception. See the root README's Privacy section.

## Video engine

Video links go through `VideoBridge.kt`, a platform channel over
[youtubedl-android](https://github.com/JunkFood02/youtubedl-android) (yt-dlp with a bundled Python).
Its version is pinned once, as `youtubedlAndroidVersion` in `android/app/build.gradle.kts`. To
upgrade: bump it, build, then import a YouTube Short and an Instagram reel on a device.

- The first video import unpacks Python into app storage (a few seconds, shown as a stage).
- Downloads go to `cacheDir/video/<import id>/` and are deleted after every import.
- yt-dlp updates itself from GitHub weekly (Settings toggle, on by default).
- Native libs are extracted on install (`useLegacyPackaging`), as the library requires.

## Release builds

Release APKs are signed with a key that never enters the repo. Create a properties file anywhere
outside the repo:

```properties
storeFile=/path/to/your-release.jks
storePassword=...
keyAlias=...
keyPassword=...
```

(`storeFile` may also be relative to the properties file.) Then build with the env var pointing at it:

```bash
SOUSBRO_KEY_PROPERTIES=/path/to/your-key.properties flutter build apk --release --split-per-abi
```

Without `SOUSBRO_KEY_PROPERTIES`, Gradle looks for `android/key.properties` (git-ignored). If neither
exists, release builds are signed with the **debug key** and Gradle prints a warning: fine for CI and
local testing, never for publishing. `*.jks`, `*.keystore` and `key.properties` are git-ignored.

To publish a release, use `scripts/release.sh` (see [CONTRIBUTING.md](../CONTRIBUTING.md#releasing)):
it builds with `SOUSBRO_KEY_PROPERTIES`, refuses APKs not signed with the release key and uploads
`SHA256SUMS.txt`, which the in-app updater requires.

R8 (minify and resource shrinking) is off for release builds: youtubedl-android ships no keep rules
and relies on reflection and JNI.

## Share to import

`ShareImportActivity` receives `text/plain` shares and runs the `shareMain` Dart entry point in a
transparent window, so the import shows as a bottom sheet over the app that shared the link. "Open"
hands off to the main app through `sousbro://open/recipe/<id>`. Both engines open the same drift DB
(shared isolate when in one process; WAL + 5 s busy timeout otherwise).

Cancel stops the import on the device: the page fetch, the yt-dlp process and any AI call.
