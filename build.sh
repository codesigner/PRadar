#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
staging=$(mktemp -d "$PWD/build/package.XXXXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/PRadar.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp Info.plist "$app/Contents/"
if [[ -n "${GITHUB_CLIENT_ID:-}" ]]; then
    plutil -replace GitHubClientID -string "$GITHUB_CLIENT_ID" "$app/Contents/Info.plist"
fi
cp Resources/*.svg "$app/Contents/Resources/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
cp LICENSE feed.py github_feed.py service.py "$app/Contents/Resources/"
./bundle-runtime.sh "$app/Contents/Resources/Runtime"
swift icon.swift "$staging/PRadar.iconset"
iconutil -c icns "$staging/PRadar.iconset" -o "$app/Contents/Resources/PRadar.icns"
swiftc -target arm64-apple-macos13.0 main.swift Docking.swift Radar.swift Preferences.swift Accounts.swift GiteaSetup.swift WindowRoom.swift Swipe.swift Trackpad.swift -o "$app/Contents/MacOS/PRadar"
codesign --force --sign "${SIGNING_IDENTITY:--}" "$app"
codesign --verify --deep --strict "$app"
rm -rf build/PRadar.app
mv "$app" build/PRadar.app
./package-dmg.sh
./packaging/cask.sh
