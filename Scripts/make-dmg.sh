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

# Версия — дата сборки, номер сборки — количество коммитов: оба растут монотонно и
# восстанавливаются из репозитория, а не из ручного счётчика в project.pbxproj.
VERSION="$(date +%Y.%m.%d)"
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  BUILD_NUMBER="$(git -C "$ROOT" rev-list --count HEAD)"
else
  BUILD_NUMBER="0"
fi

rm -rf "$BUILD"
xcodebuild -project "$ROOT/ThreeProxyManager.xcodeproj" \
  -scheme ThreeProxyManager \
  -configuration Release \
  -derivedDataPath "$BUILD" \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  build

APP="$BUILD/Build/Products/Release/ThreeProxyManager.app"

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
DMG="$DIST/ThreeProxyManager-$VERSION-$BUILD_NUMBER.dmg"
rm -f "$DMG"
hdiutil create -volname "ThreeProxyManager $VERSION ($BUILD_NUMBER)" \
  -srcfolder "$STAGE" -ov -format UDZO -fs HFS+ "$DMG"

if [[ -n "$IDENTITY" ]]; then
  codesign --force --sign "$IDENTITY" "$DMG"
fi

echo "Готово: $DMG (версия $VERSION, сборка $BUILD_NUMBER)"
