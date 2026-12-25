# Contributing to PRadar

Use fictional pull requests and accounts in examples, fixtures and screenshots. Keep private hosts, repository names, login records and credentials out of issues and patches.

1. Build on Apple silicon with Xcode Command Line Tools. Run `./build.sh`.
2. Run `python3 -B -m unittest`, `./test-drawer.sh` and `./test-package.sh`. Run `swiftc Swipe.swift TestSwipe.swift -o build/test-swipe && build/test-swipe` for gesture changes.
3. Update all three localizations and both READMEs for user-facing changes. Test at 160 and 245 points.
4. Describe the behavior, reproduction steps, tests and remaining limitations in your pull request.

## Desktop parity

For every user-facing change, review both the SwiftUI and WPF implementations in the same pull request. Share wording through `Resources/*.lproj/Localizable.strings` and keep worker events compatible with both clients. Document any intentional OS-specific behavior.

Run the Python suite including `test_parity.py`, the Mac drawer tests and the Windows tests in `windows/build.ps1`. Compare first sync, refresh with existing cards, cancellation, retries and simultaneous accounts when changing sync behavior. Record which checks ran on each OS and identify any that still need verification.

## Packaging

The build generates `build/homebrew-tap/Casks/pradar.rb` from the signed arm64 DMG. Rebuilding the image changes its SHA-256. Publish the exact image under its matching version tag, compare the downloaded digest and only then copy the generated file to `Casks/pradar.rb` in `codesigner/homebrew-tap`. Keep released assets immutable.

After the tap and matching release are available, use `brew install --cask codesigner/tap/pradar`, `brew upgrade --cask pradar` and `brew uninstall --cask pradar`. Uninstalling leaves user preferences and account data intact. The tap does not change macOS signing or notarization checks.
