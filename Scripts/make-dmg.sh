#!/bin/bash
# Собирает Release и упаковывает ThreeProxyManager.app в DMG (dist/).
#
#   ./Scripts/make-dmg.sh                       # ad-hoc подпись (как в проекте)
#   ./Scripts/make-dmg.sh "Developer ID Application: Имя (TEAMID)"
#
# Второй вариант переподписывает .app с hardened runtime — нужно перед нотаризацией.
set -euo pipefail

IDENTITY="${1:-}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build/dmg"
DIST="$ROOT/dist"

rm -rf "$BUILD"
xcodebuild -project "$ROOT/ThreeProxyManager.xcodeproj" \
  -scheme ThreeProxyManager \
  -configuration Release \
  -derivedDataPath "$BUILD" \
  build

APP="$BUILD/Build/Products/Release/ThreeProxyManager.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"

if [[ -n "$IDENTITY" ]]; then
  # Отдельного .entitlements в проекте нет: App Sandbox выключен, ничего доп. не требуется.
  codesign --force --deep --options runtime --timestamp --sign "$IDENTITY" "$APP"
  codesign --verify --strict --verbose=2 "$APP"
fi

STAGE="$BUILD/stage"
rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

mkdir -p "$DIST"
DMG="$DIST/ThreeProxyManager-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "ThreeProxyManager $VERSION" \
  -srcfolder "$STAGE" -ov -format UDZO -fs HFS+ "$DMG"

if [[ -n "$IDENTITY" ]]; then
  codesign --force --sign "$IDENTITY" "$DMG"
fi

echo "Готово: $DMG"
