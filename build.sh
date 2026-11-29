#!/bin/zsh
# Baut EizoMac.app in ./build und signiert sie (stabile Signatur → Bedienungshilfen-Freigabe bleibt erhalten).
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=build/EizoMac.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/EizoMac "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID/{print $2; exit}')}"
codesign --force --options runtime --sign "${IDENTITY:--}" "$APP"
echo "Fertig: $APP (signiert mit: ${IDENTITY:-ad-hoc})"
if [[ "${1:-}" == "--install" ]]; then
  pkill -x EizoMac 2>/dev/null || true
  rm -rf /Applications/EizoMac.app && cp -R "$APP" /Applications/
  open /Applications/EizoMac.app
  echo "Installiert nach /Applications und gestartet."
fi
