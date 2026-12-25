<p align="center">
  <img src="./docs/images/pradar.png" width="112" alt="PRadar owl with a Git branch and an approval checkmark">
</p>
<h1 align="center">PRadar</h1>
<p align="center"><strong>Never miss a review.</strong></p>
<p align="center"><strong>English</strong> · <a href="./README.zh-CN.md">简体中文</a></p>

**Which PR needs you next?** PRadar brings review requests and @mentions from GitHub and self-hosted Gitea into one desktop sidebar. Check what changed, see whether CI passed and decide what can wait, all from your editor.

**v1.2.0** adds Windows x64 support. Both macOS and Windows now show sync progress and retry timed-out reads up to twice.

[Releases](https://github.com/codesigner/PRadar/releases) · [Get started](#get-started) · [Windows guide](windows/README.md) · [Build and test](#build-and-test)

![PRadar showing a GitHub mention and a Gitea review request beside a PR preview with passing CI and two approvals.](./docs/images/preview-en.png)

*PRadar [v1.1.0](https://github.com/codesigner/PRadar/releases/tag/v1.1.0) with sample data. Hover over a card in either queue to see the description, review decisions and available CI results.*

## Get started

### Windows

Requires Windows 10 x64 (build 19041 or later) or Windows 11 x64. Choose a [release with Windows assets](https://github.com/codesigner/PRadar/releases) or [build from source](#build-and-test) if the binaries are not yet available. Run `PRadar-1.2.0-win-x64-Setup.exe` or extract the entire portable ZIP and launch `PRadar.exe`. Both include .NET and Python. The installer is unsigned.

Press `Alt+R` to toggle the sidebar, `Ctrl+R` to refresh and `Ctrl+,` for settings. After sign-in, an unpinned sidebar starts collapsed. You can also open it from the system tray or screen edge. See the [Windows guide](windows/README.md) for docking, shortcuts and diagnostics.

### macOS

**Apple silicon · macOS 13 or later** · The app includes Python and runs without Homebrew or a Git CLI.

**Homebrew** · Use the [PRadar tap](https://github.com/codesigner/homebrew-tap). If you installed the DMG manually, quit PRadar and move the existing app out of Applications first.

```sh
brew install --cask codesigner/tap/pradar
```

**Direct download** · Get the Apple silicon DMG from the [latest release](https://github.com/codesigner/PRadar/releases/latest). Open the disk image and drag PRadar into Applications. You can also [build from source](#build-and-test).

Both installation methods use the same ad hoc signed app. It has no Apple notarization. macOS may block first launch.

### First launch

1. Open PRadar. If you already use **gh** or **gt**, choose whether to connect the detected account.
2. Otherwise, authorize **GitHub.com** with a device code in your browser, or enter your **Gitea** server and choose browser or password sign-in.
3. Open **… → Accounts** to add more accounts, even on different servers. Their PRs appear together. Use the filter beside the queues to focus on one account or repository.

<details>
<summary>Sign-in options, private repositories and Gitea setup</summary>

### Use a signed-in CLI account

On first launch, select a detected **gh** (GitHub.com) or **gt** (Gitea) account, or choose **Not Now**. You can connect both services. Later, open **Accounts** and select **gh** under GitHub or **gt** under Gitea. If no account appears, run `gh auth login` or `gt auth login` in Terminal and try again.

PRadar runs read-only API requests through the CLI with its existing access, including any accessible private repositories. It saves the server and account identity without importing the CLI token. Keep the tool installed and signed in. **Sign out** disconnects PRadar only. PRadar uses the active gh identity. Use browser authorization for additional GitHub accounts. PRadar never switches your terminal account.

### GitHub.com

Choose **Sign in with GitHub**, copy the device code into the GitHub page that opens, and confirm access. PRadar syncs automatically after authorization.

Public repositories are the default. Enabling private repositories requests GitHub’s `repo` scope, which also grants write access. PRadar only reads PR data.

### Self-hosted Gitea

Enter a trusted hostname such as `git.example.org`, optionally with a port. PRadar supports HTTPS servers hosted at the domain root. To connect another server, open **… → Accounts**. Under **Add account**, select **Gitea → Change server**. Existing accounts stay connected.

- Choose **Sign in with Gitea**. If the server publishes a PRadar registration, the browser opens for authorization. Otherwise, sign in to the temporary Gitea settings window. PRadar finds an existing public app or fills out a registration for you to review and submit. Authorization continues in your default browser. You may need to sign in there too.
- **Password sign-in** accepts a Gitea username or verified email address and requires no OAuth client ID. With two-factor authentication, enter a six-digit code. Email sign-in also needs the next code because resolving your username and creating a token are separate authenticated requests. Each sign-in creates a read-only `PRadar-…` token through the [Gitea API](https://docs.gitea.com/development/api-usage/#generating-and-listing-api-tokens). Only the token is saved for sync. Revoke unused tokens in Gitea settings under Applications. If the server disables password authentication, use the browser or a personal token.
- To use a personal access token, expand **Advanced**. Grant only `read:user`, `read:organization`, `read:repository`, and `read:issue`.

</details>

## What needs my review?

You approved a PR yesterday. Today a teammate pushes a fix, tags you in a comment, and asks you to review again. **The new mention and request appear in Pending.** The push alone would not have added a task.

On macOS and Windows, the first sync shows the current stage. When PRadar checks individual PRs, the count and percentage show how many it has checked. Saving follows this step. Later syncs keep existing cards visible and show progress in the footer. Timed-out sync reads get two retries with a visible retry indicator. Failed PRs are checked again on the next sync. Windows sync logs and macOS unified logs (subsystem app.pradar.mac, category sync) include PR numbers, operation names, page numbers and attempt numbers for failed reads.

| Look here | What you see | What to do |
| --- | --- | --- |
| **Pending** | Direct requests, team requests, repeat requests and @mentions, newest first by default | Click a title to open the PR or jump to the comment. |
| **Review list** | Other open, non-draft PRs that still list you or your team as reviewers, most recently updated first | Check these when you have time. Previously reviewed PRs show **Reviewed**. |

Only pending events count toward the badge. Direct and team requests for the same PR share one card and one notification. Each @mention remains separate. A new invitation reopens a locally completed review. Once the last event is handled, the PR can return to the review list if you are still a reviewer.

<details>
<summary>What clears a request or mention?</summary>

- Submitting a review, including a comment-only review, handles earlier requests. Approving also handles earlier mentions. A teammate’s approval leaves your mentions pending.
- Opening a link or dismissing a notification leaves the event pending. **Mark done** and **Reopen** change your local inbox only.
- Requests and the review list exclude drafts, work in progress and your own PRs. The review list combines individual and team assignments into one entry per PR. Mentions can also come from inline replies and review comments.

</details>

### Work through the queue

Use **Sort → Smart priority** to start with mentions, then repeat requests, direct invitations and team invitations. Older events gain priority each day. You can also sort by time or repository.

| Action | Shortcut or control |
| --- | --- |
| Preview a PR | Select with ↑ or ↓ and press **Space**, or hover for about ¾ of a second. Details stay in memory for two minutes. |
| Open the PR or comment | **Return** clears the unread dot and leaves the event pending. Right-click to mark it unread again. |
| Finish a pending event locally | Press **D**. This sends no review to the server. Undo with **Filters → Done → Reopen**. |
| Come back later | Click the clock for 15 minutes, an hour, 3 PM if still ahead, 9 AM tomorrow or a custom time. Use **Filters → Snoozed → clock → Resume now** to bring it back early. |
| Close the preview | Press **Esc**. With the preview closed, Esc hides an unpinned sidebar. |

**What happens to the menu bar count?** Temporary filters leave the count and notifications unchanged. Snoozing removes that event from both until it returns. A fresh request on the same PR can still appear. To hide an entire repository from both queues, the count and notifications for one account, right-click a card and choose **Mute repository**. Undo in **Settings → Notifications → Muted repositories**.

## Swipe to open and close

The gesture, pinning and system settings instructions below describe macOS. On Windows, touchpad support depends on the driver. See the [Windows guide](windows/README.md) for shortcuts, window placement and tray controls.

Swipe right with two fingers **from the left edge of the trackpad** to open PRadar. Swipe left with two fingers to hide it when unpinned.

![Two fingers start at the left edge of the trackpad and swipe right to open PRadar, then swipe left to close it.](./docs/images/workflow-en.gif)

The gesture always starts on the left, whichever edge you dock on. The right edge stays available for macOS Notification Center. You can also press **⌥R**, click the menu bar owl or hover over the edge handle.

<details>
<summary>How edge gestures work</summary>

Start one finger within the leftmost 5.5% of the trackpad and the other within the leftmost 19%. Move both fingers right by more than 8.5% of the trackpad width. Starting in the middle will not open the drawer.

The right edge remains available for macOS Notification Center. PRadar uses the private macOS MultitouchSupport interface. It processes touch positions in memory on your Mac without saving or transmitting them. The foreground app may also receive the gesture. You can disable gestures in Settings. If a macOS update breaks gesture support, the menu bar and handle still work.

</details>

## Pin the sidebar

Pinning is available on the left and right edges. Moving to the top or bottom automatically unpins the panel. Click the **pin** at the top of the sidebar. It turns blue, and PRadar stays visible while you work. Click it again to unpin.

With **Accessibility** access, PRadar moves and resizes other windows to make room. Without it, the sidebar stays on top of them.

If PRadar needs permission when you click the pin, choose **Open Accessibility Settings** and turn on **PRadar**. If it is missing, click **+** and select PRadar in Applications. Choose **Not Now** to keep the sidebar on top without moving windows. You can open settings from the sidebar later.

![The pointer clicks the pin. PRadar stays on the left as the editor moves right. Clicking the pin again restores the editor’s position.](./docs/images/pin-en.gif)

<details>
<summary>Which windows move when I pin the sidebar?</summary>

PRadar remembers the dock position, size and pin state after a restart. With Accessibility enabled, it adjusts standard windows on the same display. If you drag a window yourself, PRadar leaves it where you put it until you unpin. Unpinning or quitting restores windows you have left unchanged. Full-screen windows, dialogs and apps with minimum size limits may still overlap. If windows stop moving after an ad hoc update, check PRadar’s Accessibility permission again.

</details>

## Dock on any edge

- **Dock on any edge.** Drag the owl or blank header space toward a screen edge. Release when the translucent outline appears. Release in the middle to cancel. In **Settings → Sidebar**, choose an edge, lock dragging, remember positions per display or reset to the left.
- **Slide along the top or bottom.** All four edges use the same single-column list. Drag the header sideways to reposition the panel. The handle stays aligned with the panel when hidden. Drag either side to change the width, or the edge facing the desktop to change the height. Double-click a handle to restore the default width (245 pt) or height (85% of available height).
- **Switch displays.** In **Settings → Sidebar → Display**, follow the pointer while unpinned, use the main display or choose a specific screen. PRadar remembers each display’s width.
- **Collapse to a 46 pt icon strip.** Drag farther toward the docked edge and release at the compact-mode prompt. Hover over the strip to peek without moving other windows. Move away to collapse it. The expand button restores the previous width.

![The same pending event in a 368 pt sidebar, a 160 pt list and a 46 pt icon strip.](./docs/images/widths-en.png)

<details>
<summary>Handle colors, keyboard shortcut and appearance</summary>

- **No trackpad?** Hover over the handle on the chosen screen edge to open PRadar without taking focus from your editor. You can also click the menu bar owl. Click outside to hide an unpinned sidebar, or press Esc when it has keyboard focus. Choose **Quit** to stop syncing.
- **Hover or click.** Move away for half a second to dismiss a hover preview. Click the handle, use the menu bar or swipe to keep the sidebar open. The handle is gray when idle, blue for pending work, purple for unread direct or repeat requests, orange for unread mentions and red for sync errors.
- **Settings** (⌘,) lets you start PRadar at login, turn hover and trackpad gestures on or off, and change or disable the global shortcut (⌥R by default). If macOS asks for approval, open Login Items from Settings.
- **Cards** show changes and file counts when available. Author images load from GitHub’s avatar host or your Gitea server. Turn them off in Settings.

</details>

## Notifications and updates

- **Sync** · Open Settings with **⌘,** or the gear. In **General**, choose 30 seconds, 1 minute (default), 3 minutes or 5 minutes. Check the last sync and retry after an error.
- **Notifications** · Expand PRadar in macOS Notification Center to open a PR or comment, snooze for an hour or mark an event done. The first sync is silent. Later syncs play at most one sound per account.
- **Quiet hours** · Set work hours, mute weekends or pause alerts for 30 or 60 minutes. Sync continues in the background.
- **Updates** · **Settings → About** checks public GitHub releases daily without using your connected accounts. Check manually, skip a version, ask again tomorrow or turn off automatic checks. You install updates yourself.

For Homebrew installations, run `brew update` followed by `brew upgrade --cask codesigner/tap/pradar`. To uninstall, run `brew uninstall --cask codesigner/tap/pradar`. Local settings remain.

## Privacy and local data

**Notification previews can show private titles and comment excerpts.** On macOS, limit previews in System Settings → Notifications → PRadar. Keep Keychain protection enabled to encrypt saved sessions.

Windows protects saved credentials with the current user’s DPAPI. Accounts, caches, settings and diagnostic logs remain in `%LOCALAPPDATA%\PRadar` after uninstalling.

<details>
<summary>What gets synced?</summary>

The first sync starts with open PRs. Later syncs also look for mentions on recently updated closed PRs. On Gitea, PRadar combines review-request, reviewed, and mention searches, checks reviewer membership against PR details, and reads inline replies on tracked PRs. It uses timeline events to identify requests. PRs missed by all searches and events withdrawn between polls may be missed. **All** in the events view shows only events still being tracked.

</details>

<details>
<summary>Keychain, token storage and sign-out</summary>

By default PRadar encrypts GitHub and Gitea sessions together with AES-256-GCM. Only the random key is stored in macOS Keychain. After migration PRadar reads it once at launch and keeps it in memory until quit. Refreshes never request Keychain access. The first upgrade may still prompt separately for each old account. PRadar checks the new file before attempting to remove old credentials.

In Accounts, **Protect tokens with macOS Keychain** changes storage for all accounts. Turning it off rewrites available tokens in **plain text**. Denying access at launch leaves the encrypted data unreadable. Sign in again to save new sessions without Keychain. If macOS reports an ambiguous error, restart to retry or turn protection off manually.

The file lives under `~/Library/Application Support/PRadar/Credentials/` (directory mode `0700`, file mode `0600`). Other processes running as you may read unencrypted tokens. Signing out removes that account from the active file. Inaccessible old Keychain items may remain. To revoke access, remove the authorization or token on the server.

</details>

<details>
<summary>Language and local data</summary>

PRadar follows the macOS language order at launch. It supports English, Simplified Chinese, and Traditional Chinese, with English as the fallback. To override the language, go to **System Settings → General → Language & Region → Applications**, select PRadar, and restart the app. PR content and handling history stay unchanged.

PRadar separates caches and handling history by server and account ID. It stores cached data in `~/Library/Application Support/PRadar` and preferences in `app.pradar.mac`. Network errors may leave the last synced results on screen. Use separate macOS accounts on shared Macs. Removing the app leaves local data in place.

</details>

## Build and test

**Windows** · Install the .NET 10 SDK and run `./windows/build.ps1` from the repository root in PowerShell 7. The script runs the shared tests, account and window checks, and UI tests in three languages. It produces a portable directory and installer. See [Windows build instructions](windows/README.md#build-and-verify).

### Build for macOS

Install Xcode Command Line Tools on an Apple silicon Mac, then run these commands from the repository root. The first two build the app and open the output folder. Double-click the PRadar disk image there to install.

```sh
./build.sh
open build/

# Optional checks
./tests/macos/test-package.sh
./tests/macos/test-drawer.sh
swiftc macos/Swipe.swift tests/macos/TestSwipe.swift -o build/test-swipe
build/test-swipe
```

The first build downloads arm64 CPython 3.13.18 from [Astral python-build-standalone](https://github.com/astral-sh/python-build-standalone/releases/tag/20261215), verifies the pinned SHA-256 checksum, and caches the archive in `build/`. No preinstalled Python is required. The outputs are `build/PRadar.app` and a versioned disk image such as `build/PRadar-1.2.0-arm64.dmg`.

`./macos/packaging/package-dmg.sh` can repackage the built app. It uses the bundled interpreter and two checksum-pinned build tools, `ds_store` and `mac_alias`, to position Finder icons and the background. These tools stay in the build cache.

`./tests/macos/test-package.sh` mounts the DMG read-only, checks the Applications shortcut, copies the app into a temporary directory, unmounts the image, verifies signatures and dynamic dependencies, and runs the tests and sync worker with an empty home directory and no external tools on `PATH`. Add `--online` to test HTTPS and parsing against a public GitHub PR without signing in. The drawer test briefly opens a separate test window.

### Distribution settings

GitHub uses the client ID bundled by the distributor. Gitea registration depends on the server.

| Setting | Purpose |
| --- | --- |
| `GITHUB_CLIENT_ID` | Override PRadar’s public GitHub client ID. Enable Device Flow for your OAuth app. |
| `SIGNING_IDENTITY` | Select a signing identity. The default is ad hoc signing. Updates may prompt for Keychain access again. |

#### Gitea browser sign-in

PRadar ships a single installer. It never requires typing a client ID. For first-time setup the temporary WebKit window uses a separate, nonpersistent data store. PRadar checks the selected host’s standard Gitea application settings for a public app named **PRadar** with the callback `http://127.0.0.1/`. It reads the public ID and remembers it by host and port after successful authorization. To repeat setup, choose **Advanced → Find PRadar in Gitea**.

For instances that restrict registration or customize the settings page, an administrator can register a public PKCE client once and publish its public ID over HTTPS at `/.well-known/pradar.json`. Serve the following JSON without authentication or redirects. This optional PRadar convention skips the settings window. Never publish a client secret.

```json
{"client_id":"YOUR_PUBLIC_CLIENT_ID"}
```

### Source and credits

| Directory | Contents |
| --- | --- |
| [macos/](macos/) | SwiftUI and AppKit sidebar, gestures, Keychain, app metadata and DMG tooling |
| [windows/](windows/) | C# and WPF sidebar, system tray, docking and installer |
| [shared/worker/](shared/worker/) | [Sync and caching](shared/worker/feed.py), [authentication and requests](shared/worker/service.py) and [GitHub events](shared/worker/github_feed.py) for both clients |
| [shared/Resources/](shared/Resources/) | Icons and interface strings in three languages |
| [tests/](tests/) | Shared logic, cross-platform parity checks and native desktop tests |

The bundled runtime installs no global packages. When updating Python, update the checksum and [license notices](./ThirdParty/Python) from `python/licenses` in the matching full archive. The build copies them into `Contents/Resources/Runtime/licenses`. Platform icons come from [Simple Icons](https://github.com/simple-icons/simple-icons).

PRadar uses the [MIT License](LICENSE). Third-party components retain their own licenses. See [Contributing](CONTRIBUTING.md).
