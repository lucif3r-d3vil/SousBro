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

## Server connection and cleartext HTTP

The server URL is set in Settings (default `http://localhost:8000`). "Test connection" calls `/health`.

| Build   | Plain `http://` allowed to                       | Config |
|---------|--------------------------------------------------|--------|
| release | `localhost` and `127.0.0.1` only; HTTPS elsewhere | `android/app/src/main/res/xml/network_security_config.xml` |
| debug   | any host                                         | `android/app/src/debug/res/xml/network_security_config.xml` |

So a release build talks to a laptop server over USB (`adb reverse`), or to a remote server over HTTPS.

### Phone over USB (no LAN exposure)

Run the server with Docker Compose (API, worker and Redis; the API is published on
`127.0.0.1:8000` only):

```bash
cd deploy && cp -n .env.example .env                                   # then fill in the LLM settings in .env
docker compose up -d --build
curl http://127.0.0.1:8000/health                                      # {"status":"ok"}
adb devices                                                            # phone listed as "device"
adb reverse tcp:8000 tcp:8000                                          # phone's localhost:8000 -> laptop's
cd ../app && flutter pub get && dart run build_runner build --delete-conflicting-outputs
flutter run
```

Without Docker (server development): `cd server && uv run uvicorn sousbro.api.main:app` plus
`uv run python -m sousbro.worker` in a second terminal, with a local Redis.

`adb reverse` lasts until the phone is unplugged or adb restarts: re-run it after reconnecting.

## Share to import

`ShareImportActivity` receives `text/plain` shares and runs the `shareMain` Dart entry point in a
transparent window, so the import shows as a bottom sheet over the app that shared the link. "Open"
hands off to the main app through `sousbro://open/recipe/<id>`. Both engines open the same drift DB
(shared isolate when in one process; WAL + 5 s busy timeout otherwise).

Cancel only stops polling on the device: the server job keeps running and its result expires
(see `docs/BACKLOG.md`).
