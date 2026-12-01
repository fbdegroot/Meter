#!/usr/bin/env bash
# Meter release pipeline, zoals Peek:
#   archive → notariseer app → staple → DMG → notariseer DMG → staple → Sparkle-handtekening → appcast.xml
#   → commit + push → GitHub-release met de DMG. Geïnstalleerde Meters zien de nieuwe versie bij hun dagelijkse check.
#
# Vooraf nodig (eenmalig, staat er al voor Peek):
#   - notarytool-profiel "AC_PASSWORD" (xcrun notarytool store-credentials AC_PASSWORD …)
#   - Sparkle EdDSA-sleutel in de sleutelhanger (dezelfde als Peek; publieke sleutel staat in project.yml)
#   - certificaat "Developer ID Application: Fabian de Groot (9U32932L68)"
#   - xcodegen en gh
#
# Gebruik:
#   Releases/release.sh            # release de versie die in project.yml staat
#   Releases/release.sh 0.2.0      # zet de versie op 0.2.0 en verhoog het buildnummer

set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
RELEASES="$ROOT/Releases"
ARTIFACTS="$RELEASES/artifacts"
KEYCHAIN_PROFILE="AC_PASSWORD"
TEAM_ID="9U32932L68"
APP_NAME="Meter"
GH_REPO="fbdegroot/Meter"
FEED_URL="https://raw.githubusercontent.com/${GH_REPO}/main/Releases/appcast.xml"
SPEC="$ROOT/project.yml"
PACKAGES="$ROOT/build/SourcePackages"

mkdir -p "$ARTIFACTS"

if [[ -n "$(git status --porcelain)" ]]; then
    echo "✗ Er staan nog niet-gecommitte wijzigingen; commit die eerst."
    exit 1
fi

# --- Versie ------------------------------------------------------------------

read_setting() { grep -E "^[[:space:]]+$1:" "$SPEC" | head -1 | sed -E 's/.*: *"?([^"]*)"?/\1/'; }
write_setting() { sed -i '' -E "s/^([[:space:]]+$1: *)\"?[^\"]*\"?/\1\"$2\"/" "$SPEC"; }

if [[ $# -ge 1 ]]; then
    VERSION="$1"
    BUILD=$(( $(read_setting CURRENT_PROJECT_VERSION) + 1 ))
    write_setting MARKETING_VERSION "$VERSION"
    write_setting CURRENT_PROJECT_VERSION "$BUILD"
    echo "→ Versie $VERSION (build $BUILD)"
else
    VERSION=$(read_setting MARKETING_VERSION)
    BUILD=$(read_setting CURRENT_PROJECT_VERSION)
    echo "→ Release $VERSION (build $BUILD)"
fi

if gh release view "v${VERSION}" --repo "$GH_REPO" >/dev/null 2>&1; then
    echo "✗ v${VERSION} bestaat al; geef een nieuw versienummer mee."
    git checkout -- "$SPEC"
    exit 1
fi

xcodegen generate -q

DMG_NAME="${APP_NAME}-${VERSION}.dmg"
DMG_PATH="$RELEASES/$DMG_NAME"
ARCHIVE_PATH="$ARTIFACTS/${APP_NAME}.xcarchive"
EXPORT_PATH="$ARTIFACTS/export"
APP_PATH="$EXPORT_PATH/${APP_NAME}.app"
rm -rf "$ARCHIVE_PATH" "$EXPORT_PATH"

# --- Bouwen en archiveren ----------------------------------------------------

echo "→ Archiveren"
ARCHIVE_LOG="$ARTIFACTS/archive.log"
if ! xcodebuild \
        -project "${APP_NAME}.xcodeproj" \
        -scheme "$APP_NAME" \
        -configuration Release \
        -archivePath "$ARCHIVE_PATH" \
        -clonedSourcePackagesDirPath "$PACKAGES" \
        -destination "generic/platform=macOS" \
        archive >"$ARCHIVE_LOG" 2>&1; then
    echo "✗ Archiveren mislukt. Laatste 60 regels:"
    tail -n 60 "$ARCHIVE_LOG"
    exit 1
fi

# --- De .app exporteren ------------------------------------------------------

EXPORT_OPTIONS="$ARTIFACTS/ExportOptions.plist"
cat > "$EXPORT_OPTIONS" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>teamID</key>
    <string>${TEAM_ID}</string>
    <key>signingStyle</key>
    <string>manual</string>
    <key>signingCertificate</key>
    <string>Developer ID Application</string>
</dict>
</plist>
EOF

echo "→ .app exporteren"
xcodebuild -exportArchive \
    -archivePath "$ARCHIVE_PATH" \
    -exportPath "$EXPORT_PATH" \
    -exportOptionsPlist "$EXPORT_OPTIONS" >/dev/null

# --- De .app notariseren -----------------------------------------------------

APP_ZIP="$ARTIFACTS/${APP_NAME}.zip"
ditto -c -k --keepParent "$APP_PATH" "$APP_ZIP"
echo "→ .app naar Apple voor notarisatie"
xcrun notarytool submit "$APP_ZIP" --keychain-profile "$KEYCHAIN_PROFILE" --wait
echo "→ Stapelen"
xcrun stapler staple "$APP_PATH"
xcrun stapler validate "$APP_PATH"
spctl -a -vvv -t exec "$APP_PATH"

# --- DMG: de app plus een snelkoppeling naar Applications -------------------

DMG_STAGE="$ARTIFACTS/dmg-stage"
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
cp -R "$APP_PATH" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"
rm -f "$DMG_PATH"
echo "→ DMG maken"
hdiutil create -volname "${APP_NAME} ${VERSION}" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null

echo "→ DMG naar Apple voor notarisatie"
xcrun notarytool submit "$DMG_PATH" --keychain-profile "$KEYCHAIN_PROFILE" --wait
xcrun stapler staple "$DMG_PATH"
xcrun stapler validate "$DMG_PATH"

# --- Sparkle-handtekening en appcast ----------------------------------------

SIGN_UPDATE="$PACKAGES/artifacts/sparkle/Sparkle/bin/sign_update"
echo "→ DMG ondertekenen voor Sparkle"
SIGN_OUTPUT=$("$SIGN_UPDATE" "$DMG_PATH")
ED_SIG=$(printf '%s' "$SIGN_OUTPUT" | sed -E 's/.*sparkle:edSignature="([^"]+)".*/\1/')
DMG_LENGTH=$(printf '%s' "$SIGN_OUTPUT" | sed -E 's/.*length="([^"]+)".*/\1/')
PUB_DATE=$(LC_ALL=en_US.UTF-8 date -u +"%a, %d %b %Y %H:%M:%S +0000")
DOWNLOAD_URL="https://github.com/${GH_REPO}/releases/download/v${VERSION}/${DMG_NAME}"

APPCAST="$RELEASES/appcast.xml"
ENTRY=$(cat <<EOF
        <item>
            <title>Version ${VERSION}</title>
            <pubDate>${PUB_DATE}</pubDate>
            <sparkle:version>${BUILD}</sparkle:version>
            <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
            <enclosure
                url="${DOWNLOAD_URL}"
                length="${DMG_LENGTH}"
                type="application/octet-stream"
                sparkle:edSignature="${ED_SIG}"/>
        </item>
EOF
)
if [[ ! -f "$APPCAST" ]]; then
    cat > "$APPCAST" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
    <channel>
        <title>${APP_NAME}</title>
        <link>${FEED_URL}</link>
        <description>Latest ${APP_NAME} releases</description>
        <language>en</language>
${ENTRY}
    </channel>
</rss>
EOF
else
    python3 -I - "$APPCAST" "$ENTRY" <<'PY'
import sys, re
path, entry = sys.argv[1], sys.argv[2]
text = open(path).read()
text = re.sub(r'(<language>[^<]*</language>\s*\n)', lambda m: m.group(1) + entry + '\n', text, count=1)
open(path, 'w').write(text)
PY
fi

# --- Commit, push en GitHub-release -----------------------------------------

PREVIOUS=$(git describe --tags --abbrev=0 2>/dev/null || true)
NOTES=$(if [[ -n "$PREVIOUS" ]]; then git log --format='- %s' "${PREVIOUS}..HEAD"; else git log --format='- %s'; fi)

echo "→ Versie en appcast committen"
git add "$SPEC" "${APP_NAME}.xcodeproj" Releases/appcast.xml
git commit -S -q -m "Release v${VERSION}"
git tag "v${VERSION}"
git push -q
git push -q origin "v${VERSION}"

echo "→ GitHub-release maken"
gh release create "v${VERSION}" "$DMG_PATH" \
    --repo "$GH_REPO" \
    --title "${APP_NAME} ${VERSION}" \
    --notes "${APP_NAME} ${VERSION} (build ${BUILD})

${NOTES}"

echo
echo "✓ v${VERSION} gepubliceerd"
echo "  DMG:     ${DOWNLOAD_URL}"
echo "  Appcast: ${FEED_URL}"
