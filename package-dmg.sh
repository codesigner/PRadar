#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export LC_ALL=C
app="${1:-build/PRadar.app}"
codesign --verify --deep --strict "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
if [[ "$version" =~ ^[0-9]+\.[0-9]+$ ]]; then version="$version.0"; fi
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
outfile="build/PRadar-$version-arm64.dmg"
mkdir -p build/tools
work=$(mktemp -d "$PWD/build/dmg.XXXXXXXX")
mount="$work/mounted"
attached=false
cleanup() {
    if $attached; then hdiutil detach "$mount" -quiet || return; fi
    rm -rf "$work"
}
trap cleanup EXIT
# Configure only the private image. Never mutate the general release app.
if [[ -n "${PRADAR_GITEA_CLIENTS:-}" ]]; then
    outfile="build/PRadar-$version-arm64-configured.dmg"
    ditto "$app" "$work/PRadar.app"
    app="$work/PRadar.app"
    python3 packaging/configure.py "$PRADAR_GITEA_CLIENTS" "$app/Contents/Info.plist"
    codesign --force --sign "${SIGNING_IDENTITY:--}" "$app"
    codesign --verify --deep --strict "$app"
fi
# Build-only tools loaded directly from verified wheels, never installed globally.
wheel() {
    local path="$1" sha="$2" file="build/tools/${1##*/}"
    if [[ ! -f "$file" ]]; then
        curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' "https://files.pythonhosted.org/packages/$path" -o "$work/download"
        echo "$sha  $work/download" | shasum -a 256 -c -
        mv "$work/download" "$file"
    fi
    echo "$sha  $file" | shasum -a 256 -c -
    wheels+=("$file")
}
wheels=()
wheel 48/9d/ced6d5b2d74d6b30e8afbb384fe7425e521ce963053a72984865aa6a326c/ds_store-1.3.4-py3-none-any.whl 6d8ae662921846c96b03c244a92aab19a5b4fb3d9cada118fc83cace9250f049
wheel ef/5f/27dfff0e5ae012b4ddcf9db0357f64d51213b881dcef7d9acdedbf5ba42b/mac_alias-2.2.4-py3-none-any.whl c20f95f75d7f966dd8ea2f84c317d4ff4abee0db9cc8a13b454891c15aa04226
swift packaging/background.swift "$work"
tiffutil -cathidpicheck "$work/background-1.tiff" "$work/background-2.tiff" -out "$work/background.tiff"
hdiutil create -size 100m -fs HFS+ -volname PRadar "$work/rw.dmg"
hdiutil attach -nobrowse -noautoopen -mountpoint "$mount" "$work/rw.dmg"
attached=true
ditto "$app" "$mount/PRadar.app"
ln -s /Applications "$mount/Applications"
cp "$work/background.tiff" "$mount/.background.tiff"
cp "$app/Contents/Resources/Review.icns" "$mount/.VolumeIcon.icns"
SetFile -a C "$mount"
"$app/Contents/Resources/Runtime/bin/python3.13" -I -S -B packaging/layout.py "$mount" "${wheels[@]}"
hdiutil detach -quiet "$mount"
attached=false
hdiutil convert -quiet "$work/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$work/installer.dmg"
codesign --force --sign "${SIGNING_IDENTITY:--}" --identifier app.pradar.mac.installer "$work/installer.dmg"
hdiutil verify -quiet "$work/installer.dmg"
mv "$work/installer.dmg" "$outfile"
echo "$outfile"
