#!/usr/bin/env bash
# Publish a SousBro release on GitHub (always a pre-release). See CONTRIBUTING.md "Releasing".
#
#   SOUSBRO_KEY_PROPERTIES=/path/to/key.properties scripts/release.sh 0.4.0-beta.1 [notes.md]
#
# Refuses on a dirty tree or failing tests, bumps app/pubspec.yaml, builds the signed split APKs,
# checks every APK's signing certificate against the release key's SHA-256, writes SHA256SUMS.txt,
# commits, tags, pushes and creates the GitHub release with the APKs and checksums. Without a
# notes file, $EDITOR opens one. The in-app updater refuses releases without SHA256SUMS.txt.
#
# The key properties file is never read here: only Gradle reads it.
set -euo pipefail

# The release key's certificate SHA-256. Every APK must be signed with exactly this certificate.
RELEASE_CERT_SHA256="c8:9e:10:dc:19:9d:12:6f:97:50:9d:6f:fd:39:79:70:2d:33:f4:df:9d:7d:9b:43:c1:4a:b8:9e:4a:75:64:40"
REPO="lucif3r-d3vil/SousBro"
ABIS=(arm64-v8a armeabi-v7a x86_64)

die() { echo "release: $*" >&2; exit 1; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/app"
trap '(cd "$APP/android" && ./gradlew --stop >/dev/null 2>&1) || true' EXIT

VERSION="${1:-}"
NOTES="${2:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] \
  || die "usage: scripts/release.sh <version, e.g. 0.4.0 or 0.4.0-beta.1> [notes.md]"
TAG="v$VERSION"
[[ -z "$NOTES" || -s "$NOTES" ]] || die "notes file '$NOTES' is missing or empty"

# --- preflight ---------------------------------------------------------------------------------
cd "$ROOT"
[[ -z "$(git status --porcelain)" ]] || die "the working tree is dirty: commit or stash first"
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && die "tag $TAG already exists"
[[ -n "${SOUSBRO_KEY_PROPERTIES:-}" ]] || die "set SOUSBRO_KEY_PROPERTIES to your key properties file"
[[ -f "${SOUSBRO_KEY_PROPERTIES/#\~/$HOME}" ]] || die "SOUSBRO_KEY_PROPERTIES doesn't point at a file"
command -v gh >/dev/null || die "gh (GitHub CLI) is required"
gh auth status >/dev/null 2>&1 || die "gh isn't signed in: run 'gh auth login'"
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"
APKSIGNER="$(ls -d "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)"
[[ -x "$APKSIGNER" ]] || die "apksigner not found under $SDK/build-tools"

# Release notes up front, so a long build isn't wasted on an empty editor.
if [[ -z "$NOTES" ]]; then
  NOTES="$(mktemp --suffix=.md)"
  printf '## SousBro %s\n\n' "$VERSION" >"$NOTES"
  "${EDITOR:-vi}" "$NOTES"
  [[ "$(grep -cv '^\s*$' "$NOTES")" -gt 1 ]] || die "release notes are empty: aborted"
fi

# --- tests -------------------------------------------------------------------------------------
cd "$APP"
flutter pub get >/dev/null
flutter analyze || die "flutter analyze failed"
flutter test || die "Flutter tests failed"
(cd android && ./gradlew :app:testDebugUnitTest -q) || die "Android unit tests failed"

# --- bump --------------------------------------------------------------------------------------
BUILD="$(sed -nE 's/^version: *[^+]+\+([0-9]+).*/\1/p' pubspec.yaml)"
[[ -n "$BUILD" ]] || die "can't read the build number from pubspec.yaml"
NEXT=$((BUILD + 1))
sed -i -E "s/^version: .*/version: $VERSION+$NEXT/" pubspec.yaml
echo "release: version $VERSION+$NEXT"

# --- build and check signatures ----------------------------------------------------------------
flutter build apk --release --split-per-abi || { git checkout -- pubspec.yaml; die "build failed"; }
OUT="$APP/build/release/$TAG"
rm -rf "$OUT" && mkdir -p "$OUT"
WANT="$(tr -d ':' <<<"$RELEASE_CERT_SHA256" | tr 'A-F' 'a-f')"
for abi in "${ABIS[@]}"; do
  src="$APP/build/app/outputs/flutter-apk/app-$abi-release.apk"
  [[ -f "$src" ]] || { git checkout -- pubspec.yaml; die "missing $src"; }
  certs="$("$APKSIGNER" verify --print-certs "$src" | sed -nE 's/^Signer #[0-9]+ certificate SHA-256 digest: *([0-9a-fA-F:]+)$/\1/p' | tr -d ':' | tr 'A-F' 'a-f')"
  if [[ "$certs" != "$WANT" ]]; then
    git checkout -- pubspec.yaml
    die "$abi APK is not signed with the release key (got: ${certs:-none}). Nothing was published."
  fi
  cp "$src" "$OUT/SousBro-$VERSION-$abi.apk"
done
(cd "$OUT" && sha256sum SousBro-*.apk >SHA256SUMS.txt && sha256sum -c --quiet SHA256SUMS.txt)
echo "release: APKs signed with the release key; checksums in $OUT/SHA256SUMS.txt"

# --- commit, tag, push, publish ----------------------------------------------------------------
cd "$ROOT"
git add app/pubspec.yaml
git commit -q -m "chore: release $TAG"
git tag -a "$TAG" -m "SousBro $TAG"
git push origin HEAD
git push origin "$TAG"
gh release create "$TAG" --repo "$REPO" --prerelease --title "SousBro $TAG" --notes-file "$NOTES" \
  "$OUT"/SousBro-*.apk "$OUT/SHA256SUMS.txt" \
  || die "the tag is pushed but 'gh release create' failed: rerun it by hand with the files in $OUT"
echo "release: published $TAG"
