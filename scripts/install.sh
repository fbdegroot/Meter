#!/bin/bash
# Bouwt Meter (Release), zet de app in ~/Applications en maakt het commando `meter` in ~/.local/bin.
set -euo pipefail
cd "$(dirname "$0")/.."

xcodegen generate -q
xcodebuild -project Meter.xcodeproj -scheme Meter -configuration Release -derivedDataPath build \
  -destination 'platform=macOS' build -quiet

mkdir -p "$HOME/Applications" "$HOME/.local/bin"
rsync -a --delete build/Build/Products/Release/Meter.app/ "$HOME/Applications/Meter.app/"

cat > "$HOME/.local/bin/meter" <<'WRAPPER'
#!/bin/bash
# Gemaakt door Meter/scripts/install.sh. Zie `meter --help`.
exec "$HOME/Applications/Meter.app/Contents/MacOS/Meter" cli "$@"
WRAPPER
chmod +x "$HOME/.local/bin/meter"

echo "Geïnstalleerd: ~/Applications/Meter.app en ~/.local/bin/meter"
