<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="branding/svg/lockup-horizontal-dark.svg">
    <img src="branding/svg/lockup-horizontal.svg" alt="SousBro" width="420">
  </picture>
</p>

<p align="center"><b>Save any recipe. Cook it your way.</b></p>

<p align="center">
  <a href="LICENSE"><img alt="License: GPL-3.0-or-later" src="https://img.shields.io/badge/license-GPL--3.0--or--later-23744A"></a>
  <img alt="Flutter" src="https://img.shields.io/badge/Flutter-3.47-02569B?logo=flutter&logoColor=white">
  <img alt="Platform: Android" src="https://img.shields.io/badge/platform-Android-3DDC84?logo=android&logoColor=white">
  <a href="https://github.com/lucif3r-d3vil/SousBro/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/lucif3r-d3vil/SousBro/actions/workflows/ci.yml/badge.svg"></a>
</p>

SousBro is a free, open-source recipe saver for Android. Share a link from a food blog, YouTube or
Instagram, and SousBro turns it into a clean, structured recipe that lives on your phone.

> **Status: preview.** Importing, reviewing, editing and translating recipes, cook mode with timers,
> scaling, the meal plan and the grocery list work today: get
> [SousBro 0.3.0](https://github.com/lucif3r-d3vil/SousBro/releases/tag/v0.3.0). Cookbooks and
> backup are on the [roadmap](#roadmap).

## Why SousBro

- **Free and open source.** GPL-3.0-or-later. No ads, no subscription, no tracking.
- **No account.** Nothing to sign up for. Your recipes stay in a database on your phone.
- **No import limits.** Imports run on your phone, so nobody meters them.
- **Bring your own free AI key.** Most recipe sites import with no AI at all. For the rest, and for
  videos, SousBro uses your own key: a free Gemini key is enough.
- **No server.** The app talks to the recipe site and your AI provider directly. There is no SousBro
  backend to go down, get sold or read your recipes.

## What works today

- **Import from any recipe site.** Share a link to SousBro, or paste it in the app. Pages with
  schema.org recipe data (most food blogs) import without AI, including named ingredient groups.
- **AI fallback** for pages without recipe data, using your key. The AI only copies ingredient lines
  from the page, and lines that aren't on the page are rejected.
- **Video import** from YouTube (videos, Shorts, youtu.be links) and Instagram reels and posts. TikTok
  and Facebook links go through the same path but have had less testing. If the caption already
  lists the ingredients, only the caption is read. Otherwise Gemini watches short clips (reading
  on-screen text as well as speech) or listens to longer ones.
- **Review before saving.** Every import ends on an edit screen. Saved recipes can be edited,
  duplicated or deleted (with Undo).
- **Background imports.** Shared links import in the background with a notification, one after
  another. The Imports screen lists every import with Cancel, Retry, Details and Clear.
- **Retries and fallbacks with cost safety.** Busy providers are retried, then your fallback models
  and providers are tried. Fallbacks never use a paid model unless you allow it.
- **On-device OCR fallback** (English, Hindi, Marathi) for videos no AI model could read, with
  language data downloaded only after you agree.
- **Translation** of saved recipes (English, Hindi, Marathi and more) with your AI key. Quantities and
  units are kept exactly, the original is never changed, and search covers both. New imports can be
  translated automatically.
- **Themes:** System, Light, Dark and AMOLED black.
- **Ingredient parsing** into quantity, range, unit, item and note, including fractions ("1½"),
  ranges ("2-3 cloves") and Indian kitchen measures (katori, pinch). The original line is always kept.
- **Your recipe list** with search across titles and ingredients, and a recipe page that always shows
  the source link and the creator.
- **Cook mode:** big ingredients to tick off, one step per screen, and the screen stays on. Timers
  are found in the steps and ring in the background, even after the phone restarts.
- **Scaling and Metric/US:** change servings (½× to 10×) with easy fractions, "to taste" lines left
  alone, and switch units, oven temperatures included. The saved recipe never changes.
- **Meal plan:** a Monday-to-Sunday week (swipe between weeks) with Breakfast, Lunch, Dinner and
  Snack. Add recipes with their own servings, or notes like "Leftovers". Move or copy with a long press.
- **Grocery list** from this week's plan, a date range or chosen recipes. Items are merged and grouped
  by aisle (Hindi and Marathi names included, such as jeera, haldi and kothimbir), pantry staples are
  left out, and the list can be shared as plain text, for example to WhatsApp.
- **Backup and restore:** one `.sousbro` file with recipes, translations, meal plan, grocery list,
  settings and photos (never your API key). Save it anywhere or share it, restore with Merge or
  Replace all, and optionally back up daily or weekly to a folder you pick.
- **In-app updates** from GitHub Releases, checked against their SHA-256 and signing key. Android
  always asks before installing.
- **A "check this import" hint** on anything the AI read, so you know to double-check it.
- **Honest failures.** Login walls, paywalls, private or age-restricted videos and bot checks are
  reported as such. SousBro never tries to get around them.

## How it works

```
link ─► clean tracking params ─┬─► web page ─► schema.org data? ── yes ─► recipe (no AI)
                               │                      └── no ──► page text ─► your AI ─► recipe
                               │
                               └─► video link ─► yt-dlp reads title + caption
                                     ├─ caption lists ingredients ─► your AI reads the caption ─► recipe
                                     ├─ otherwise (Gemini) ─► a short clip (video + sound), the audio,
                                     │  or a public YouTube link, plus the caption ─► Gemini ─► recipe
                                     └─ no model could read it ─► on-device OCR + caption ─► your AI
```

Quantities and units always come from SousBro's own rule-based parser, never from the AI, so scaling
works on numbers you can trust. Videos are read with
[yt-dlp](https://github.com/yt-dlp/yt-dlp) on the phone. Clips and audio are sent to Gemini's API and
deleted right after. Other AI providers get the caption (and OCR text) only. Busy providers are
retried, then your fallbacks are tried; every attempt is listed in the import's Details.

## Getting started

1. **Install the app.** Download the latest APK from
   [Releases](https://github.com/lucif3r-d3vil/SousBro/releases/tag/v0.3.0) (currently 0.3.0, a
   preview; it installs over earlier versions and keeps your recipes). Most phones need `app-arm64-v8a-release.apk`. The release notes list the signing
   certificate's SHA-256 so you can verify it. Or [build it from source](#build-from-source).
2. **Get a free Gemini API key** at [aistudio.google.com/apikey](https://aistudio.google.com/apikey).
   You only need it for pages without recipe data and for videos.
3. **Paste the key** in SousBro under **Settings → AI provider** and tap **Test**.
4. **Share a recipe link** to SousBro from your browser, YouTube or Instagram.

OpenRouter and any OpenAI-compatible HTTPS endpoint work too. Reading a video's audio needs Gemini.

## Build from source

You need Flutter (stable, 3.47 or later) and the Android SDK.

```bash
cd app
flutter pub get
dart run build_runner build --delete-conflicting-outputs   # drift database code
flutter analyze
flutter test

# arm64 debug APK
flutter build apk --debug --split-per-abi --target-platform android-arm64
adb install -r build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk
```

## Privacy

**What leaves your phone, and where it goes:**

| To | What | When |
|---|---|---|
| The recipe site or video platform | A normal HTTPS request for the page or video, like a browser. For videos: metadata, and the audio when needed | When you import a link |
| Where the recipe's photo is hosted | A request for the photo | When a recipe is shown |
| Your AI providers (e.g. Google for Gemini; fallbacks only if you stored their keys) | The page's text, or a video's title and caption, plus a short clip, its audio or YouTube link (Gemini), or on-device OCR text. A recipe's text when you translate it. Your API key, to that provider only | Only when an import or translation needs AI |
| GitHub (`api.github.com`, `github.com`) | An update check and download for yt-dlp | Once a week when you import a video (can be turned off), or when you tap **Update video engine** |
| GitHub (`github.com/tesseract-ocr`, `raw.githubusercontent.com`) | A download of the OCR language data, checked against pinned checksums | Once, only after you agree |
| GitHub (`api.github.com`, `github.com`, GitHub's release download hosts) | A check for a newer SousBro, and its download when you choose to install it | At most once a day when the app opens (can be turned off), or when you tap **Check now** |

Backups go only where you save or share them (Downloads, Drive, a folder you pick), and never
include your API key.

**What never leaves your phone:** your recipe collection and your API key (kept in Android's
encrypted storage, never in logs or exports). There are no analytics, no crash reporting, no ads and
no SousBro servers.

## Roadmap

- Cookbooks and tags
- Image and text import
- Household sharing and a home-screen widget

See [docs/BACKLOG.md](docs/BACKLOG.md) for details.

## Screenshots

Coming soon. See [docs/screenshots/](docs/screenshots/).

## Contributing

Bug reports, especially imports that fail, are very welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Credits

- [yt-dlp](https://github.com/yt-dlp/yt-dlp) reads video links.
- [youtubedl-android](https://github.com/JunkFood02/youtubedl-android) runs yt-dlp on Android.
- [Seal](https://github.com/JunkFood02/Seal) was the inspiration for running yt-dlp on the phone.
- [recipe-scrapers](https://github.com/hhursev/recipe-scrapers) was the original reference for
  reading recipe pages.
- [Bricolage Grotesque](https://fonts.google.com/specimen/Bricolage+Grotesque) and
  [Inter](https://rsms.me/inter/) fonts, under the SIL Open Font License.
- Built with [Flutter](https://flutter.dev). Every library's license is listed in the app under
  **Settings → Open-source licenses**.

## License

SousBro is free software: you can redistribute it and/or modify it under the terms of the
[GNU General Public License](LICENSE), version 3 or (at your option) any later version.

SousBro is for personal use. It fetches a page only when you ask, one at a time, like a browser. It
never crawls in the background, never bypasses bot protection or paywalls, and always keeps the
source link and creator.
