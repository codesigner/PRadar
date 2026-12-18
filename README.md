<p align="center">
  <img src="./docs/images/pradar.png" width="112" alt="PRadar owl with a Git branch and an approval checkmark">
</p>
<h1 align="center">PRadar for macOS</h1>
<p align="center"><strong>Never miss a review.</strong></p>
<p align="center"><strong>English</strong> · <a href="./README.zh-CN.md">简体中文</a></p>

**See which pull requests need your attention without leaving your editor.** PRadar brings GitHub and self-hosted Gitea into one Mac sidebar. The menu bar count tells you how many requests and mentions are waiting, even when the sidebar is closed.

<p align="center"><a href="#swipe-to-open-and-close">Two-finger swipe</a> · <a href="#pin-pradar-to-the-left">Pin to the left</a> · <a href="#get-started">Get started</a> · <a href="#what-needs-my-review">How reviews work</a> · <a href="#sidebar-controls">Sidebar controls</a> · <a href="#build-and-test">Build and test</a></p>

## Swipe to open and close

Swipe right with two fingers **from the left edge of the trackpad** to open PRadar. Swipe left with two fingers to hide it when unpinned.

![Two fingers start at the left edge of the trackpad and swipe right to open PRadar, then swipe left to close it.](./docs/images/workflow-en.gif)

## Pin PRadar to the left

Click the **pin** at the top of the sidebar. It turns blue, and PRadar stays visible while you work. Click it again to unpin.

With **Accessibility** access, PRadar moves and resizes other windows to make room. Without it, the sidebar stays on top of them.

![The pointer clicks the pin. PRadar stays on the left as the editor moves right. Clicking the pin again restores the editor’s position.](./docs/images/pin-en.gif)

## What needs my review?

You approved a PR yesterday. Today a teammate pushes a fix, tags you in a comment, and asks you to review again. **The new mention and request appear in Pending.** The push alone would not have added a task.

| Look here | What you see | What to do |
| --- | --- | --- |
| **Events → Pending** | Direct requests, team requests, repeat requests and @mentions, newest first | Click a title to open the PR or jump to the comment. |
| **Review list** | Other open PRs that still list you or your team as reviewers, most recently updated first | Check these when you have time. Previously reviewed PRs show **Reviewed**. |

Only pending events count toward the badge. Direct and team requests for the same PR share one card and one notification. Each @mention remains separate. A new invitation reopens a locally completed review. Once the last event is handled, the PR can return to the review list if you are still a reviewer.

<details>
<summary>What clears a request or mention?</summary>

- Submitting a review, including a comment-only review, handles earlier requests. Approving also handles earlier mentions. A teammate’s approval leaves your mentions pending.
- Opening a link or dismissing a notification leaves the event pending. **Mark done** and **Reopen** change your local inbox only.
- Requests and the review list exclude drafts, work in progress and your own PRs. The review list combines individual and team assignments into one entry per PR. Mentions can also come from inline replies and review comments.

</details>

## Get started

**Apple silicon · macOS 13 or later** · The app includes Python and runs without Homebrew or a Git CLI.

1. **Install PRadar.** Download the Apple silicon DMG from the [latest release](https://github.com/codesigner/PRadar/releases/latest) or [build from source](#build-and-test). Open the disk image, drag PRadar into Applications, then launch it from there. The default build is ad hoc signed and has no Apple notarization. macOS may block first launch.
2. **Connect an account.** For GitHub, copy the device code and confirm it in your browser. For Gitea, enter your HTTPS server and choose browser or password sign-in. Use the account button to add the other platform.
3. **Open a pending event.** Click the owl in the menu bar or swipe in from the left. Switch between **All**, **GitHub** and **Gitea** to filter both queues. The menu bar and notifications always cover both accounts.

Click the **bell** to enable notifications. If PRadar needs permission when you click the pin, choose **Open Accessibility Settings** and turn on **PRadar**. If it is missing, click **+** and select PRadar in Applications. Choose **Not Now** to keep the sidebar on top without moving windows. You can open settings from the sidebar later.

<details>
<summary>Sign-in options, private repositories and Gitea setup</summary>

### Use a signed-in CLI account

On first launch, select a detected **gh** (GitHub.com) or **gt** (Gitea) account, or choose **Not Now**. You can connect both services. Later, open **Accounts** and select **gh** under GitHub or **gt** under Gitea. If no account appears, run `gh auth login` or `gt auth login` in Terminal and try again.

PRadar runs read-only API requests through the CLI with its existing access, including any accessible private repositories. It saves the server and account identity without importing the CLI token. Keep the tool installed and signed in. **Sign out** disconnects PRadar only. To switch identities, disconnect and select the new account.

### GitHub.com

Choose **Sign in with GitHub**, copy the device code into the GitHub page that opens, and confirm access. PRadar syncs automatically after authorization.

Public repositories are the default. Enabling private repositories requests GitHub’s `repo` scope, which also grants write access. PRadar only reads PR data.

### Self-hosted Gitea

Enter a trusted hostname such as `git.example.org`, optionally with a port. PRadar supports HTTPS servers hosted at the domain root. Sign out before changing servers.

- Choose **Sign in with Gitea**. If the server publishes a PRadar registration, the browser opens for authorization. Otherwise, sign in to the temporary Gitea settings window. PRadar finds an existing public app or fills out a registration for you to review and submit. Authorization continues in your default browser. You may need to sign in there too.
- **Password sign-in** accepts a Gitea username or verified email address and requires no OAuth client ID. With two-factor authentication, enter a six-digit code. Email sign-in also needs the next code because resolving your username and creating a token are separate authenticated requests. Each sign-in creates a read-only `PRadar-…` token through the [Gitea API](https://docs.gitea.com/development/api-usage/#generating-and-listing-api-tokens). Only the token is saved for sync. Revoke unused tokens in Gitea settings under Applications. If the server disables password authentication, use the browser or a personal token.
- To use a personal access token, expand **Advanced**. Grant only `read:user`, `read:organization`, `read:repository`, and `read:issue`.

</details>

## Sidebar controls

![The same pending event in a 368 pt sidebar, a 160 pt list and a 46 pt icon strip.](./docs/images/widths-en.png)

- **Resize** by dragging the right edge. The list goes down to 160 pt. Double-click the edge to restore the default width of 245 pt.
- **Keep just the icons.** Drag farther left and release at the compact-mode prompt. Hover over the strip to peek without moving other windows. Move away to collapse it. The bottom button restores the previous width.
- **No trackpad?** Click the menu bar owl or the handle on the left edge of the screen. Press Esc or click outside to hide an unpinned sidebar. Choose **Quit** to stop syncing.
- **Start at login** by adding PRadar to Login Items in System Settings.

<details>
<summary>Which windows move when I pin the sidebar?</summary>

PRadar remembers the width and pin state after a restart. With Accessibility enabled, it adjusts standard windows on the same display. If you drag a window yourself, PRadar leaves it where you put it until you unpin. Unpinning or quitting restores windows you have left unchanged. Full-screen windows, dialogs and apps with minimum size limits may still overlap. If windows stop moving after an ad hoc update, check PRadar’s Accessibility permission again.

</details>

<details>
<summary>How edge gestures work</summary>

Start one finger within the leftmost 5.5% of the trackpad and the other within the leftmost 19%. Move both fingers right by more than 8.5% of the trackpad width. Starting in the middle will not open the drawer.

The right edge remains available for macOS Notification Center. PRadar uses the private macOS MultitouchSupport interface. It processes touch positions in memory on your Mac without saving or transmitting them. The foreground app may also receive the gesture. You can disable gestures in the drawer. If a macOS update breaks gesture support, the menu bar and handle still work.

</details>

## Notifications and privacy

PRadar syncs every 60 seconds. Expand the PRadar stack in macOS Notification Center to see individual pending events. Click a notification to open the PR or comment. The first sync is silent. Each subsequent sync can play a sound for at most one new event per account.

**Notification previews can show private titles and comment excerpts.** Limit previews in System Settings → Notifications → PRadar. Keep Keychain protection enabled to encrypt saved sessions.

<details>
<summary>What gets synced?</summary>

The first sync starts with open PRs. Later syncs also look for mentions on recently updated closed PRs. On Gitea, PRadar combines review-request, reviewed, and mention searches, checks reviewer membership against PR details, and reads inline replies on tracked PRs. It uses timeline events to identify requests. PRs missed by all searches and events withdrawn between polls may be missed. **All** in the events view shows only events still being tracked.

</details>

<details>
<summary>Keychain, token storage and sign-out</summary>

By default PRadar encrypts GitHub and Gitea sessions together with AES-256-GCM. Only the random key is stored in macOS Keychain. After migration PRadar reads it once at launch and keeps it in memory until quit. Refreshes never request Keychain access. The first upgrade may still prompt separately for each old account. PRadar checks the new file before attempting to remove old credentials.

In Accounts, **Protect tokens with macOS Keychain** changes storage for both accounts. Turning it off rewrites available tokens in **plain text**. Denying access at launch leaves the encrypted data unreadable. Sign in again to save new sessions without Keychain. If macOS reports an ambiguous error, restart to retry or turn protection off manually.

The file lives under `~/Library/Application Support/PRadar/Credentials/` (directory mode `0700`, file mode `0600`). Other processes running as you may read unencrypted tokens. Signing out removes that account from the active file. Inaccessible old Keychain items may remain. To revoke access, remove the authorization or token on the server.

</details>

<details>
<summary>Language and local data</summary>

PRadar follows the macOS language order at launch. It supports English, Simplified Chinese, and Traditional Chinese, with English as the fallback. To override the language, go to **System Settings → General → Language & Region → Applications**, select PRadar, and restart the app. PR content and handling history stay unchanged.

PRadar separates caches and handling history by server and account ID. It stores cached data in `~/Library/Application Support/PRadar` and preferences in `app.pradar.mac`. Network errors may leave the last synced results on screen. Use separate macOS accounts on shared Macs. Removing the app leaves local data in place.

</details>

## Build and test

Install Xcode Command Line Tools on an Apple silicon Mac, then run these commands from the repository root. The first two build the app and open the output folder. Double-click the PRadar disk image there to install.

```sh
./build.sh
open build/

# Optional checks
./test-package.sh
./test-drawer.sh
swiftc Swipe.swift TestSwipe.swift -o build/test-swipe
build/test-swipe
```

The first build downloads arm64 CPython 3.13.18 from [Astral python-build-standalone](https://github.com/astral-sh/python-build-standalone/releases/tag/20261215), verifies the pinned SHA-256 checksum, and caches the archive in `build/`. No preinstalled Python is required. The outputs are `build/PRadar.app` and a versioned disk image such as `build/PRadar-1.0.0-arm64.dmg`.

`./package-dmg.sh` can repackage the built app. It uses the bundled interpreter and two checksum-pinned build tools, `ds_store` and `mac_alias`, to position Finder icons and the background. These tools stay in the build cache.

`./test-package.sh` mounts the DMG read-only, checks the Applications shortcut, copies the app into a temporary directory, unmounts the image, verifies signatures and dynamic dependencies, and runs the tests and sync worker with an empty home directory and no external tools on `PATH`. Add `--online` to test HTTPS and parsing against a public GitHub PR without signing in. The drawer test briefly opens a separate test window.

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

Swift handles the interface, gestures, notifications, and Keychain. [feed.py](./feed.py) handles syncing, events, and caching. [service.py](./service.py) handles authentication and HTTPS. [github_feed.py](./github_feed.py) adapts GitHub events.

The bundled runtime installs no global packages. When updating Python, update the checksum and [license notices](./ThirdParty/Python) from `python/licenses` in the matching full archive. The build copies them into `Contents/Resources/Runtime/licenses`. Platform icons come from [Simple Icons](https://github.com/simple-icons/simple-icons).
