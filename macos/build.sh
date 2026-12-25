#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
staging=$(mktemp -d "$PWD/build/package.XXXXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/PRadar.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp macos/Info.plist "$app/Contents/"
if [[ -n "${GITHUB_CLIENT_ID:-}" ]]; then
    plutil -replace GitHubClientID -string "$GITHUB_CLIENT_ID" "$app/Contents/Info.plist"
fi
cp shared/Resources/*.svg "$app/Contents/Resources/"
cp -R shared/Resources/*.lproj "$app/Contents/Resources/"
cp LICENSE shared/worker/*.py "$app/Contents/Resources/"
./macos/packaging/bundle-runtime.sh "$app/Contents/Resources/Runtime"
swift macos/packaging/icon.swift "$staging/PRadar.iconset"
iconutil -c icns "$staging/PRadar.iconset" -o "$app/Contents/Resources/PRadar.icns"
swiftc -target arm64-apple-macos13.0 macos/*.swift -o "$app/Contents/MacOS/PRadar"
codesign --force --sign "${SIGNING_IDENTITY:--}" "$app"
codesign --verify --deep --strict "$app"
rm -rf build/PRadar.app
mv "$app" build/PRadar.app
./macos/packaging/package-dmg.sh
./macos/packaging/cask.sh
