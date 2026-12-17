# PRadar for macOS

**Never miss a review.**

**English** · [简体中文](./README.zh-CN.md)

PRadar brings **GitHub and Gitea pull requests** into one macOS menu bar inbox. Swipe right from the left edge of your trackpad to see who requested a review, where someone mentioned you, and which other PRs still list you as a reviewer.

**Apple silicon · macOS 13 or later · Python included**

## Two queues, one inbox

| Queue | What appears here | Sort order |
| --- | --- | --- |
| **Events** | Direct and team review requests, re-requests, and direct @mentions | Newest event first |
| **Review list** | Open PRs that list you or your team as a reviewer and have no pending events | Most recently updated PR first |

Only pending events count toward the menu bar badge and notifications. A PR with a pending event stays out of the review list. Once you handle its last event, it returns to the list if you or your team are still reviewers.

For example, a teammate requests your review and then mentions you in a comment. Approving the PR handles both events. A new mention or review request after your approval appears in Pending.

- **Review requests** skip drafts, work in progress, and your own PRs. Submitting a review, including a comment-only review, handles earlier requests. A new request creates another event. Pushing commits alone does not.
- **Mentions** in comments, review bodies, and inline replies are handled by your next approval or when you mark them done. A comment-only review or another reviewer’s approval leaves them pending. Opening a link leaves the event pending. **Mark done** and **Reopen** only change local state.
- **Review list** combines individual and team assignments into one row per PR. It excludes drafts, work in progress, and your own PRs. A reviewer assignment without a matching request event belongs here. Previously reviewed PRs carry a **Reviewed** label.

Connect one account per platform. With both connected, choose **All**, **GitHub**, or **Gitea** to filter both queues. The numbers beside the platforms show pending events. The menu bar and notifications always include both platforms.

## Get started

1. Download the Apple silicon `.dmg` from [Releases](../../releases/latest). Open the disk image and drag **PRadar** onto the **Applications** folder. Once copying finishes, eject the disk image and launch PRadar from Applications. The current build uses an ad hoc signature and has not been notarized by Apple. macOS may block the first launch.
2. Sign in to either platform. Use the account button in the upper-right corner to connect the other platform or sign out.
3. Click the bell to enable notifications. Click a PR title to open the PR or the relevant comment in your browser.

The packaged app runs without Homebrew, Xcode, a separate Python installation, or the GitHub and Gitea command-line tools. To build your own copy, see [Build and test](#build-and-test).

### GitHub.com

Choose **Sign in with GitHub**, copy the device code into the GitHub page that opens, and confirm access. PRadar syncs automatically after authorization.

Public repositories are the default. Enabling private repositories requests GitHub’s `repo` scope, which also grants write access. PRadar only reads PR data.

### Self-hosted Gitea

Enter a trusted hostname such as `git.example.org`, optionally with a port. PRadar supports HTTPS servers hosted at the domain root. Sign out before changing servers.

- Choose **Sign in with Gitea**. If the server publishes a PRadar registration, the browser opens for authorization. Otherwise, sign in to the temporary Gitea settings window. PRadar finds an existing public app or fills out a registration for you to review and submit. Authorization continues in your default browser. You may need to sign in there too.
- **Password sign-in** accepts a Gitea username or verified email address and requires no OAuth client ID. With two-factor authentication, enter a six-digit code. Email sign-in also needs the next code because resolving your username and creating a token are separate authenticated requests. Each sign-in creates a read-only `PRadar-…` token through the [Gitea API](https://docs.gitea.com/development/api-usage/#generating-and-listing-api-tokens). Only the token is saved for sync. Revoke unused tokens in Gitea settings under Applications. If the server disables password authentication, use the browser or a personal token.
- To use a personal access token, expand **Advanced**. Grant only `read:user`, `read:organization`, `read:repository`, and `read:issue`.

By default PRadar encrypts GitHub and Gitea sessions together with AES-256-GCM. Only the random key is stored in macOS Keychain. After migration PRadar reads it once at launch and keeps it in memory until quit. Refreshes never request Keychain access. The first upgrade may still prompt separately for each old account. PRadar checks the new file before attempting to remove old credentials.

In Accounts, **Protect tokens with macOS Keychain** changes storage for both accounts. Turning it off rewrites available tokens in **plain text**. Denying access at launch leaves the encrypted data unreadable. Sign in again to save new sessions without Keychain. If macOS reports an ambiguous error, restart to retry or turn protection off manually.

The file lives under `~/Library/Application Support/PRadar/Credentials/` (directory mode `0700`, file mode `0600`). Other processes running as you may read unencrypted tokens. Signing out removes that account from the active file. Inaccessible old Keychain items may remain. To revoke access, remove the authorization or token on the server.

## Using the drawer

| Action | How |
| --- | --- |
| Open | Swipe right with two fingers from the left edge of the trackpad, click the menu bar count, or click or drag the left handle to the right. |
| Close | Swipe left, press Esc, click the double chevron, or click outside the drawer. |
| Pin | Click the pin in the header to keep PRadar beside a left-hand Dock. Click again to unpin. |
| Compact mode | Drag the right edge past the minimum width and release when prompted. Hover over the top-left icon strip to open the drawer. Move away to collapse it. Click the bottom icon to restore the previous width. |
| Resize | Drag the right edge. Double-click it to restore the default width. |
| Stop syncing | Choose **Quit**. Closing the drawer keeps PRadar running. |
| Start at login | Add PRadar to Login Items in System Settings. |

Pinning keeps the full drawer or the compact strip visible across restarts. Hovering over the strip leaves the other windows in place. Grant **System Settings → Privacy & Security → Accessibility** to let PRadar move and narrow standard windows on that display. Windows you drag manually keep their position until you unpin. Unpinning or quitting restores unchanged windows. Without permission the drawer floats above windows. Full-screen windows, dialogs and apps with minimum size limits may still overlap.

PRadar remembers the drawer width and adjusts it for smaller displays. The right-edge gesture remains available for macOS Notification Center.

<details>
<summary>How edge gestures work</summary>

Start one finger within the leftmost 5.5% of the trackpad and the other within the leftmost 19%. Move both fingers right by more than 8.5% of the trackpad width. Starting in the middle will not open the drawer.

PRadar uses the private macOS MultitouchSupport interface. It processes touch positions in memory on your Mac without saving or transmitting them. The foreground app may also receive the gesture. You can disable gestures in the drawer. If a macOS update breaks gesture support, the menu bar and handle still work.

</details>

### Notifications and sync

PRadar checks the HTTPS APIs every 60 seconds. Each pending event gets a notification with the repository, PR number, title, requester, target, event time and a comment excerpt when available. Expand the PRadar stack in Notification Center to see individual events. Click one to open its PR or comment. Dismissing a notification leaves the event pending. The first sync is silent. Each account sync can play a sound for at most one new event. Handling the event removes its notification. Notification previews may include private repository information. You can limit previews in System Settings → Notifications → PRadar.

The first sync starts with open PRs. Later syncs also look for mentions on recently updated closed PRs. On Gitea, PRadar combines review-request, reviewed, and mention searches, checks reviewer membership against PR details, and reads inline replies on tracked PRs. It uses timeline events to identify requests. PRs missed by all searches and events withdrawn between polls may be missed. **All** in the events view shows only events still being tracked.

### Language and local data

PRadar follows the macOS language order at launch. It supports English, Simplified Chinese, and Traditional Chinese, with English as the fallback. To override the language, go to **System Settings → General → Language & Region → Applications**, select PRadar, and restart the app. PR content and handling history stay unchanged.

PRadar separates caches and handling history by server and account ID. It stores cached data in `~/Library/Application Support/PRadar` and preferences in `app.pradar.mac`. Network errors may leave the last synced results on screen. Use separate macOS accounts on shared Macs. Removing the app leaves local data in place.

## Build and test

Install Xcode Command Line Tools on an Apple silicon Mac, then run these commands from the repository root.

```sh
./build.sh
./test-package.sh
./test-drawer.sh
swiftc Swipe.swift TestSwipe.swift -o build/test-swipe
build/test-swipe
```

The first build downloads arm64 CPython 3.13.18 from [Astral python-build-standalone](https://github.com/astral-sh/python-build-standalone/releases/tag/20261215), verifies the pinned SHA-256 checksum, and caches the archive in `build/`. No preinstalled Python is required. The outputs are `build/PRadar.app` and a versioned disk image such as `build/PRadar-1.6.0-arm64.dmg`.

`./package-dmg.sh` can repackage the built app. It uses the bundled interpreter and two checksum-pinned build tools, `ds_store` and `mac_alias`, to position Finder icons and the background. These tools stay in the build cache.

`./test-package.sh` mounts the DMG read-only, checks the Applications shortcut, copies the app into a temporary directory, unmounts the image, verifies signatures and dynamic dependencies, and runs the tests and sync worker with an empty home directory and no external tools on `PATH`. Add `--online` to test HTTPS and parsing against a public GitHub PR without signing in. The drawer test briefly opens a separate test window.

### Distribution settings

The distributor configures OAuth once. End users do not need to register an app.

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
