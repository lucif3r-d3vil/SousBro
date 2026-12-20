<p align="center">
  <img src="branding/svg/lockup-horizontal.svg" alt="SousBro" width="420">
</p>

**SousBro** is a free, open-source recipe saver for Android. Share a recipe link with it and SousBro turns the page into a clean, structured recipe you can organize, scale and cook from.

- **No import limits:** everything runs on your phone. AI steps use your own API key (a free Gemini key is enough).
- **No server, no account:** the app fetches pages and talks to your AI provider directly. Nothing goes through a SousBro backend, because there isn't one.
- **Android-first, offline-first, open formats:** your recipes live in a local database on your device. No lock-in.

> **Status:** early development. Web recipe import works on the device today. Video import (YouTube, Instagram, TikTok) is next.

## How import works

1. Share a link to SousBro (or paste it in the app). Tracking parameters are stripped first.
2. The phone fetches the page over HTTPS, the way a browser would.
3. If the page has schema.org recipe data (most food blogs do), SousBro maps it directly. **No AI and no key needed.**
4. If it doesn't, SousBro sends the page's main text to the AI provider you chose, with your key. The AI only copies ingredient lines from the page. Quantities and units come from SousBro's own deterministic parser, and lines that aren't in the page are rejected. These imports get a "check this import" hint.
5. If a site blocks the request (a login, a paywall or bot protection), SousBro tells you so. It never tries to get around it.

## AI settings (bring your own key)

In **Settings → AI provider**, pick one:

| Provider | Base URL | Model |
|---|---|---|
| Gemini (default) | `https://generativelanguage.googleapis.com/v1beta/openai` | `gemini-3.5-flash-lite` |
| OpenRouter | `https://openrouter.ai/api/v1` | required. Pick one at openrouter.ai/models (models ending in `:free` cost nothing) |
| Custom | any OpenAI-compatible HTTPS endpoint | required |

Get a free Gemini key at [aistudio.google.com](https://aistudio.google.com/apikey). Keys are stored per provider in Android's encrypted storage (`flutter_secure_storage`) and only ever sent to that provider. **Test** checks the key by listing the provider's models.

## Build

Needs the Flutter stable SDK and the Android SDK.

```bash
cd app
flutter pub get
flutter test
flutter analyze

# split arm64 debug APK for manual install
flutter build apk --debug --split-per-abi --target-platform android-arm64
adb install -r build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk
```

## Repo layout

| Folder | What |
|---|---|
| `app/` | The Flutter app |
| `legacy/` | The old Python import server, kept only as reference for the Dart port. It will be deleted. |
| `branding/` | Official logo and icons |
| `docs/` | Backlog and docs |

## Data model

Recipes are stored and exported as JSON close to schema.org `Recipe`:

```
Recipe {
  id: uuid, title, description?, servings?, prep_min?, cook_min?, total_min?,
  ingredient_groups: [{ name?, items: [{ raw, quantity?, quantity_max?, unit?, item, note? }] }],
  steps: [{ text, timer_sec? }],
  tags: [], cuisine?, meal_type?, diet: [],
  nutrition?: { kcal?, protein_g?, carbs_g?, fat_g? },
  image_url?, source_url?, source_author?, source_platform?,
  language?, notes?, created_at, updated_at, deleted_at?
}
```

- `raw` is the ingredient line exactly as the source wrote it. It is always kept.
- Ranges use `quantity_max`: "2-3 cloves garlic" is `quantity: 2, quantity_max: 3, unit: "clove"`.
- Units are canonical names: metric (`g`, `ml`, ...), US (`cup`, `tbsp`, `oz`, ...) and Indian kitchen measures (`katori`, `pinch`, ...).

## Ethics

SousBro is for personal use. It fetches a page only when you ask, one at a time, like a browser. It never crawls in the background, never bypasses bot protection or paywalls, and always keeps the source link and creator.

## License

SousBro is free software under the [GNU General Public License v3.0 or later](LICENSE) (`GPL-3.0-or-later`). Video import uses [youtubedl-android](https://github.com/JunkFood02/youtubedl-android) (GPLv3).
