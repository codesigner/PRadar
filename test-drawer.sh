#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=build/DrawerTest.app
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
mkdir -p "$app/Contents/Resources"
swift icon.swift build/DrawerTest.iconset
iconutil -c icns build/DrawerTest.iconset -o "$app/Contents/Resources/PRadar.icns"
cp Resources/*.svg "$app/Contents/Resources/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
plutil -replace CFBundleIdentifier -string app.pradar.mac.DrawerTest "$app/Contents/Info.plist"
if [[ -n "${LOGIN_PREVIEW:-}" ]]; then
    plutil -replace GitHubClientID -string drawer-test "$app/Contents/Info.plist"
fi
swiftc -target arm64-apple-macos13.0 -D DRAWER_TEST main.swift Docking.swift Radar.swift Preferences.swift Accounts.swift GiteaSetup.swift WindowRoom.swift Swipe.swift Trackpad.swift TestDrawer.swift -o "$app/Contents/MacOS/PRadar"
codesign -f -s - "$app"
for lang in en zh-Hans zh-Hant; do
    EXPECTED_LANG="$lang" "$app/Contents/MacOS/PRadar" -AppleLanguages "($lang)"
done
