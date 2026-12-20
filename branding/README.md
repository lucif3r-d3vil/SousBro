# SousBro brand pack: Buddy Toque

This is the official SousBro logo and icon set. Put this folder in the repo at `branding/`.

## What's inside

| Folder | Contents |
|---|---|
| `svg/` | Vector masters. Edit these and regenerate everything else from them. |
| `png/` | Ready-made PNGs: the mark in light, dark and round versions, the glyph, the single-colour glyph, the wordmark and lockups (`@4x`). |
| `android/` | Drop-in `res/` folders: legacy and round launcher icons, adaptive icon layers (foreground, monochrome), the adaptive XML, the background colour and Android 12+ splash icons. |
| `ios/` | `AppIcon-1024.png`: full-bleed with no transparency, as Apple requires. iOS rounds the corners itself. |
| `store/` | Play Store icon (512), App Store icon (1024) and the Play feature graphic (1024×500). |
| `web/` | Favicons (`.ico`, `.svg`, 16/32 PNG), PWA icons (192/512 plus a maskable 512) and `apple-touch-icon.png`. |
| `tokens.json` | Brand colours and fonts. |

## Key files

- `svg/mark.svg`: the main logo, a rounded square.
- `svg/mark-fullbleed.svg`: a square with no rounded corners, for stores and iOS, which add their own shape.
- `svg/adaptive-foreground.svg`: the glyph sized for Android's 108dp adaptive canvas, inside its 66dp safe zone. Pair it with a background of `#F2542D`.
- `svg/adaptive-monochrome.svg`: the single-colour glyph that Android 13+ tints to match the user's theme.
- `svg/wordmark*.svg` and `svg/lockup-*.svg`: the "SousBro" name, with the text converted to outlines so no font is needed.

## Colours

| Name | Hex | Use |
|---|---|---|
| Tomato | `#F2542D` | Brand colour, icon background, primary buttons |
| Tomato on dark | `#FF7A55` | Brand accent on charcoal backgrounds |
| Charcoal | `#1E1B18` | Text, dark-mode background |
| Cream | `#FFF8EE` | App background, the hat on the icon |
| Herb | `#23744A` | Success states and tags |

## Fonts

- **Bricolage Grotesque** ExtraBold 800 for the logo and headings.
- **Inter** 400, 500 and 600 for the app UI.

Both are under the SIL Open Font License and available on Google Fonts.

## Flutter setup

Add this to `app/pubspec.yaml`:

```yaml
dev_dependencies:
  flutter_launcher_icons: ^0.14.0
  flutter_native_splash: ^2.4.0

flutter_launcher_icons:
  android: true
  ios: true
  image_path: "../branding/png/mark-1024.png"
  image_path_ios: "../branding/ios/AppIcon-1024.png"
  remove_alpha_ios: true
  adaptive_icon_background: "#F2542D"
  adaptive_icon_foreground: "../branding/android/mipmap-xxxhdpi/ic_launcher_foreground.png"
  adaptive_icon_monochrome: "../branding/android/mipmap-xxxhdpi/ic_launcher_monochrome.png"
  web:
    generate: true
    image_path: "../branding/web/icon-512.png"
    background_color: "#FFF8EE"
    theme_color: "#F2542D"

flutter_native_splash:
  color: "#F2542D"
  image: "../branding/android/drawable-xxxhdpi/splash_icon.png"
  android_12:
    color: "#F2542D"
    image: "../branding/android/drawable-xxxhdpi/splash_icon.png"
```

Then run:

```bash
cd app
dart run flutter_launcher_icons
dart run flutter_native_splash:create
```

Alternatively, copy `android/*` straight into `app/android/app/src/main/res/`.

## Rules

- Don't redraw, recolour or stretch the mark. Use these files.
- Keep clear space around the mark of at least 25% of its width.
- Don't use the icon smaller than 16 px.
- On photos or busy backgrounds, use the rounded-square mark, not the bare glyph.
