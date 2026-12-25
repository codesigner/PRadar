#!/bin/bash
# Package the pinned arm64 interpreter without using a machine-local Python.
set -euo pipefail
cd "$(dirname "$0")/../.."
export LC_ALL=C
dest="${1:?Expected destination directory}"
version=3.13.18
release=20261215
url="https://github.com/astral-sh/python-build-standalone/releases/download/$release/cpython-$version%2B$release-aarch64-apple-darwin-install_only_stripped.tar.gz"
sha=d48c41b0e03bb060c3a87e18b00e4b1947671fb0286fa6c9066e1637f40c82c8
archive="build/cpython-$version-$release-arm64.tar.gz"
mkdir -p build
tmp=$(mktemp -d "$PWD/build/python.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
verify() {
    echo "$sha  $1" | /usr/bin/shasum -a 256 -c -
}
if [[ ! -f "$archive" ]] || ! verify "$archive"; then
    curl --fail --location --retry 3 --proto '=https' --proto-redir '=https' "$url" -o "$tmp/download"
    verify "$tmp/download"
    mv "$tmp/download" "$archive"
fi
/usr/bin/tar -xzf "$archive" -C "$tmp" python/bin/python3.13 python/lib/python3.13
stdlib="$tmp/python/lib/python3.13"
rm -rf "$stdlib"/{site-packages,ensurepip,venv,idlelib,tkinter,turtledemo,config-*} "$stdlib"/lib-dynload/_tkinter.*.so
cp -R ThirdParty/Python "$tmp/python/licenses"
for binary in "$tmp/python/bin/python3.13" "$stdlib"/lib-dynload/*.so; do
    codesign --force --sign "${SIGNING_IDENTITY:--}" "$binary"
done
mv "$tmp/python" "$dest"
