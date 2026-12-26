#!/bin/bash
# Requires Xcode 27 and a macOS 27 SDK.
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# -gt 1 || ($# -eq 1 && "$1" != --dmg) ]]; then
  echo "Usage: ./build.sh [--dmg]" >&2
  exit 2
fi

scratch="$(mktemp -d /private/tmp/Drift-build.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
app="$scratch/Drift.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources" dist
cp Info.plist "$app/Contents/"
cp LICENSE Assets/DriftTemplate.svg "$resources/"
for locale in en zh-Hans; do
  table="$locale.lproj/Localizable.strings"
  mkdir -p "$resources/$locale.lproj"
  plutil -convert binary1 -o "$resources/$table" "Resources/$table"
done

plist() { plutil -extract "$1" raw -o - "$2"; }
minimum="$(plist LSMinimumSystemVersion Info.plist)"
version="$(plist CFBundleShortVersionString Info.plist)"
xcrun actool Assets/AppIcon.icon --compile "$resources" --platform macosx \
  --minimum-deployment-target "$minimum" --target-device mac --app-icon AppIcon \
  --output-partial-info-plist "$scratch/icons.plist" --output-format human-readable-text --warnings --errors
test -s "$resources/Assets.car"
test -s "$resources/AppIcon.icns"
for field in CFBundleIconFile CFBundleIconName; do
  test "$(plist "$field" "$scratch/icons.plist")" = "$(plist "$field" Info.plist)"
done

helper="$app/Contents/Helpers/DriftLock"
agent="$app/Contents/Library/LaunchAgents"
mkdir -p "$(dirname "$helper")" "$agent"
cp LockHelper/io.github.taozhangrc.Drift.LockPlayback.plist "$agent/"
plutil -lint "$agent/io.github.taozhangrc.Drift.LockPlayback.plist"
xcrun swiftc -swift-version 5 -O -whole-module-optimization -parse-as-library \
  -target "arm64-apple-macosx$minimum" -file-prefix-map "$PWD=." \
  -module-cache-path "$scratch/modules" -Xlinker -dead_strip \
  LockHelper/DriftLock.swift Sources/{AerialCatalog,DesktopPlan,Localization,WallpaperSwitch}.swift -o "$helper"
xcrun strip -x "$helper"
codesign --force -s - --timestamp=none "$helper"

desktop="$app/Contents/Helpers/DriftDesktop"
cp DesktopHelper/io.github.taozhangrc.Drift.Desktop.plist "$agent/"
plutil -lint "$agent/io.github.taozhangrc.Drift.Desktop.plist"
xcrun swiftc -swift-version 5 -O -whole-module-optimization -parse-as-library \
  -target "arm64-apple-macosx$minimum" -file-prefix-map "$PWD=." \
  -module-cache-path "$scratch/modules" -Xlinker -dead_strip \
  DesktopHelper/*.swift Sources/{AerialCatalog,DesktopImageStore,DesktopPlan,Localization,WallpaperSwitch}.swift -o "$desktop"
xcrun strip -x "$desktop"
codesign --force -s - --timestamp=none "$desktop"

xcrun swiftc -swift-version 5 -O -whole-module-optimization -parse-as-library \
  -target "arm64-apple-macosx$minimum" -file-prefix-map "$PWD=." \
  -module-cache-path "$scratch/modules" Sources/*.swift -o "$app/Contents/MacOS/Drift"
xcrun strip -x "$app/Contents/MacOS/Drift"
plutil -lint "$app/Contents/Info.plist"
codesign --force -s - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
if [[ -d dist/Drift.app ]]; then
  test "$(plist CFBundleIdentifier dist/Drift.app/Contents/Info.plist)" = "$(plist CFBundleIdentifier Info.plist)"
  mv dist/Drift.app "$scratch/old.app"
fi
mv "$app" dist/
echo "Built dist/Drift.app"

if [[ $# -eq 1 ]]; then
  dmg="Drift-$version-arm64.dmg"
  mkdir "$scratch/image"
  ditto --norsrc --noextattr --noacl dist/Drift.app "$scratch/image/Drift.app"
  ln -s /Applications "$scratch/image/Applications"
  hdiutil create -quiet -volname Drift -fs HFS+ -format UDZO \
    -srcfolder "$scratch/image" "$scratch/$dmg"
  hdiutil verify -quiet "$scratch/$dmg"
  mv "$scratch/$dmg" dist/
  (cd dist && shasum -a 256 "$dmg" > "$dmg.sha256")
  echo "Built dist/$dmg and its SHA-256 checksum"
fi
