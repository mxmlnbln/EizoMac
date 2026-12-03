#!/bin/zsh
# Builds an ad-hoc signed EizoMac-<version>.dmg in ./build (no personal signing identity in the binary).
# With --publish it also tags v<version>, pushes the tag and creates the GitHub release with the DMG.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
DMG="build/EizoMac-$VERSION.dmg"

SIGN_IDENTITY=- ./build.sh
STAGE=$(mktemp -d)
cp -R build/EizoMac.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "EizoMac $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
rm -rf "$STAGE"
echo "Fertig: $DMG ($(shasum -a 256 "$DMG" | cut -c1-16)…)"

if [[ "${1:-}" == "--publish" ]]; then
  [[ -z "$(git status --porcelain)" ]] || { echo "Arbeitsverzeichnis nicht sauber – erst committen."; exit 1; }
  git push -q
  NOTES="${RELEASE_NOTES:-Release $VERSION}
"$'\n'"SHA-256: \`$(shasum -a 256 "$DMG" | cut -d' ' -f1)\`"
  gh release create "v$VERSION" "$DMG" --title "EizoMac $VERSION" --notes "$NOTES" --target "$(git rev-parse HEAD)"
fi
