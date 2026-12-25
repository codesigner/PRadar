#!/bin/bash
# Generate a third-party tap from the exact signed image that will be uploaded.
set -euo pipefail
cd "$(dirname "$0")/../.."
version=$(plutil -extract CFBundleShortVersionString raw macos/Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
image="build/PRadar-$version-arm64.dmg"
codesign --verify --strict "$image"
checksum=$(shasum -a 256 "$image" | awk '{print $1}')
target=build/homebrew-tap/Casks
mkdir -p "$target"
cat > "$target/pradar.rb" <<EOF
cask "pradar" do
  version "$version"
  sha256 "$checksum"

  url "https://github.com/codesigner/PRadar/releases/download/v#{version}/PRadar-#{version}-arm64.dmg"
  name "PRadar"
  desc "Pull request review sidebar for GitHub and Gitea"
  homepage "https://github.com/codesigner/PRadar"

  depends_on arch: :arm64
  depends_on macos: ">= :ventura"

  app "PRadar.app"
end
EOF
echo "$target/pradar.rb"
