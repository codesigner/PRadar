#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
staging=$(mktemp -d "$PWD/build/package.XXXXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/PRadar.app"
mkdir -p "$app/Contents/"{MacOS,Resources} build/Review.iconset
cp Info.plist "$app/Contents/"
if [[ -n "${GITHUB_CLIENT_ID:-}" ]]; then
    plutil -replace GitHubClientID -string "$GITHUB_CLIENT_ID" "$app/Contents/Info.plist"
fi
if [[ -n "${GITEA_CLIENT_ID:-}" ]]; then
    : "${GITEA_HOST:?Set GITEA_HOST to the server hostname for this client ID}"
    plutil -replace GiteaHost -string "$GITEA_HOST" "$app/Contents/Info.plist"
    plutil -replace GiteaClientID -string "$GITEA_CLIENT_ID" "$app/Contents/Info.plist"
fi
cp Resources/*.svg "$app/Contents/Resources/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
cp feed.py github_feed.py service.py "$app/Contents/Resources/"
./bundle-runtime.sh "$app/Contents/Resources/Runtime"
swift icon.swift
iconutil -c icns build/Review.iconset -o "$app/Contents/Resources/Review.icns"
swiftc -target arm64-apple-macos13.0 main.swift Accounts.swift Swipe.swift Trackpad.swift -o "$app/Contents/MacOS/PRadar"
codesign --force --sign "${SIGNING_IDENTITY:--}" "$app"
codesign --verify --deep --strict "$app"
rm -rf build/PRadar.app
mv "$app" build/PRadar.app
app=build/PRadar.app
ditto -c -k --keepParent "$app" build/PRadar-arm64.zip
