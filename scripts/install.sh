#!/bin/bash
# Installeert Meter in /Applications en maakt het commando `meter` in ~/.local/bin.
#
#   scripts/install.sh                 # de nieuwste release van GitHub (ondertekend, genotariseerd, updatet zichzelf)
#   scripts/install.sh --from-source   # zelf bouwen uit deze map (Release), voor als je aan Meter werkt
set -euo pipefail
cd "$(dirname "$0")/.."
APP=/Applications/Meter.app

if [[ "${1:-}" == "--from-source" ]]; then
  xcodegen generate -q
  xcodebuild -project Meter.xcodeproj -scheme Meter -configuration Release -derivedDataPath build \
    -destination 'platform=macOS' build -quiet
  # macOS laat een programma een ondertekende app in /Applications alleen overschrijven met App-beheer.
  if ! rsync -a --delete build/Build/Products/Release/Meter.app/ "$APP/" 2>/dev/null; then
    echo "✗ macOS staat niet toe dat deze terminal $APP overschrijft (App-beheer)."
    echo "  Geef de terminal App-beheer in Systeeminstellingen › Privacy en beveiliging › App-beheer,"
    echo "  of start de nieuwe versie uit build/Build/Products/Release, of breng een release uit:"
    echo "  dan werkt Meter zichzelf bij via Sparkle."
    exit 1
  fi
else
  WORK=$(mktemp -d)
  gh release download --repo fbdegroot/Meter --pattern 'Meter-*.dmg' --dir "$WORK"
  MOUNT=$(hdiutil attach -nobrowse -readonly "$WORK"/Meter-*.dmg | awk -F'\t' '/\/Volumes\//{print $NF}')
  rsync -a --delete "$MOUNT/Meter.app/" "$APP/"
  hdiutil detach -quiet "$MOUNT"
  rm -rf "$WORK"
fi

# Een oudere kopie uit ~/Applications zou naast deze blijven staan.
rm -rf "$HOME/Applications/Meter.app"

mkdir -p "$HOME/.local/bin"
cat > "$HOME/.local/bin/meter" <<'WRAPPER'
#!/bin/bash
# Gemaakt door Meter/scripts/install.sh. Zie `meter --help`.
exec /Applications/Meter.app/Contents/MacOS/Meter cli "$@"
WRAPPER
chmod +x "$HOME/.local/bin/meter"

echo "Geïnstalleerd: $APP ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")) en ~/.local/bin/meter"
