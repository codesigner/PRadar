#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=build/DrawerTest.app
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
mkdir -p "$app/Contents/Resources"
cp Resources/*.svg "$app/Contents/Resources/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
plutil -replace CFBundleIdentifier -string app.pradar.mac.DrawerTest "$app/Contents/Info.plist"
if [[ -n "${LOGIN_PREVIEW:-}" ]]; then
    plutil -replace GitHubClientID -string drawer-test "$app/Contents/Info.plist"
    plutil -replace GiteaHost -string git.example.org "$app/Contents/Info.plist"
    plutil -replace GiteaClientID -string drawer-test "$app/Contents/Info.plist"
fi
swiftc -target arm64-apple-macos13.0 -D DRAWER_TEST main.swift Accounts.swift Swipe.swift Trackpad.swift TestDrawer.swift -o "$app/Contents/MacOS/PRadar"
codesign -f -s - "$app"
for lang in en zh-Hans zh-Hant; do
    EXPECTED_LANG="$lang" "$app/Contents/MacOS/PRadar" -AppleLanguages "($lang)"
done
