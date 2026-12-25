#!/bin/bash
# Exercise a relocated release without any Python or command-line tools on PATH.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
mount="$tmp/volume"
attached=false
cleanup() {
    if $attached; then hdiutil detach "$mount" -quiet || return; fi
    rm -rf "$tmp"
}
trap cleanup EXIT
mkdir "$tmp/Clean Mac" "$tmp/home"
version=$(plutil -extract CFBundleShortVersionString raw macos/Info.plist)
if [[ "$version" =~ ^[0-9]+\.[0-9]+$ ]]; then version="$version.0"; fi
image="${PRADAR_DMG:-build/PRadar-$version-arm64.dmg}"
codesign --verify --strict "$image"
hdiutil verify -quiet "$image"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$image"
attached=true
[[ "$(readlink "$mount/Applications")" == /Applications ]]
[[ -s "$mount/.DS_Store" && -s "$mount/.background.tiff" && -s "$mount/.VolumeIcon.icns" ]]
ditto "$mount/PRadar.app" "$tmp/Clean Mac/PRadar.app"
hdiutil detach -quiet "$mount"
attached=false
app="$tmp/Clean Mac/PRadar.app"
res="$app/Contents/Resources"
python="$res/Runtime/bin/python3.13"
codesign --verify --deep --strict "$app"
for binary in "$python" "$res"/Runtime/lib/python3.13/lib-dynload/*.so; do
    codesign --verify --strict "$binary"
    if otool -L "$binary" | tail -n +2 | grep -vE '^[[:space:]]+(/usr/lib/|/System/Library/)'; then
        echo "Unexpected dependency in $binary" >&2
        exit 1
    fi
done
run_python() {
    env -i HOME="$tmp/home" PATH=/nonexistent PYTHONHOME=/missing PYTHONPATH=/missing "$python" -E -S -B "$@"
}
run_python -m unittest
cd "$res"
# An unconfigured OAuth request returns before contacting the network.
reply=$(run_python "$res/feed.py" <<< '{"host":"github.com","login":true}')
[[ "$reply" == '{"failure": "client"}' ]]
run_python - "${1:-}" <<'PY'
import pathlib, ssl, sys
import feed, github_feed, service
root = pathlib.Path.cwd().resolve()
assert pathlib.Path(sys.prefix).resolve() == root / "Runtime"
for module in (feed, github_feed, service, ssl):
    assert pathlib.Path(module.__file__).resolve().is_relative_to(root)
assert ssl.create_default_context().get_ca_certs()
if sys.argv[1] == "--online":
    client = service.Client(service.GITHUB, None)
    issue = client.get("repos/gitify-app/gitify/issues/3800")
    result = github_feed.inspect(client.get, feed, issue, "pradar-test", {}, None)
    assert result["repo"] == "gitify-app/gitify" and result["number"] == 3800
    preview = feed.preview(client.get, "gitify-app/gitify", 3800, True)
    assert "summary" in preview and "approvals" in preview
    print("Public PR read and preview passed")
PY
codesign --verify --deep --strict "$app"
echo "Relocated package passed"
