<p align="center"><img src="assets/icon/decache-icon-256.png" width="128" alt="Decache icon"></p>

<h1 align="center">Decache</h1>

<p align="center">Get back the gigabytes your dev tools leave behind.<br>
<a href="https://filipebatista.github.io/decache/">Website</a> · <a href="../../releases/latest">Download</a></p>
<p align="center">
  <a href="https://github.com/filipebatista/decache/actions/workflows/ci.yml"><img src="https://github.com/filipebatista/decache/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/filipebatista/decache/releases/latest"><img src="https://img.shields.io/github/v/release/filipebatista/decache?include_prereleases&label=release" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/filipebatista/decache" alt="License: Apache-2.0"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-lightgrey" alt="macOS 14+">
</p>

Decache is a macOS app for Android, Kotlin Multiplatform and iOS developers. It finds old Gradle
caches, unpacked IDEs, Kotlin/Native toolchains, stale build folders, emulators, simulators and
Docker images and build cache, and Android SDK versions your projects no longer use. It shows you
everything it found, and removes only what you tick.

## Screenshots

From a real scan on a developer Mac. Nothing in these was removed except where a screenshot says so.

<p align="center">
  <img src="docs/screenshots/welcome.jpg" width="720" alt="First-run welcome: choose whether removed items go to the Trash (recommended) or are deleted right away">
</p>

<p align="center">
  <img src="docs/screenshots/results.jpg" width="720" alt="Android SDK components: each row has one plain line, one Safe to delete pill and a size; Details shows how to recreate it">
</p>

<p align="center">
  <img src="docs/screenshots/inline-delete.jpg" width="720" alt="A row that skips the Trash expands in place with what is lost, a red Delete permanently button and Cancel">
</p>

<p align="center">
  <img src="docs/screenshots/clean-confirmation.jpg" width="480" alt="Confirmation sheet: Move 136 MB to the Trash">
  <img src="docs/screenshots/settings.jpg" width="300" alt="Settings, General tab: Trash or delete right away, with per-section overrides">
</p>


## What it cleans

Gradle-unpacked IDEs · unused Gradle versions · Kotlin/Native toolchains · JetBrains caches ·
idle git worktrees · build output of inactive projects · npm/uv/pip/CocoaPods/Homebrew caches ·
Xcode DerivedData and DeviceSupport · stale Android emulators and system images · stale iOS
simulators · Android SDK platforms, build-tools and NDKs that no project names · Docker (unused
images by default; build cache and stopped containers if you ask).

The newest versions and active projects are always kept.

## Safe by default

- A scan never deletes anything. You review, tick and confirm.
- On first launch you choose what happens to removed items: **Move to the Trash** (recommended) or
  **Delete right away**. Nothing can be removed before you choose. You can change it later, and override it per section.
- Only items rated **Safe to delete** are ticked for you. Anything that may hold your own data, like an
  emulator or a worktree with uncommitted changes, is marked **Review first** and starts unticked.
- Items that skip the Trash say **No undo** on the row. Expanding one shows what is lost and asks again
  with a red **Delete permanently** button.
- Sections Decache can't read are shown as **Not available** (for example "Docker isn't running" or "No access to
  Projects"), never as an empty result.
- Gradle caches stay locked while a Gradle daemon is running.
- Every run is logged to `~/Library/Logs/Decache/history.log`.

It also lives in the menu bar, with free space at a glance and a Quick Clean for plain caches.

## Install

Download the DMG from [Releases](../../releases/latest), or:

```sh
brew install --cask filipebatista/tap/decache   # app + decache command
```

Decache isn't notarised by Apple yet, so macOS blocks it on first launch. On macOS 15 or later,
Control-click ▸ Open no longer works. Instead:

1. Open Decache. macOS says it can't be verified; click **Done**.
2. Open **System Settings → Privacy & Security**, scroll to the message about Decache, and click **Open Anyway**.
3. Confirm with your password. You have about an hour to do this.

If macOS says the app is "damaged" instead, remove the download quarantine flag (this only affects Decache):

```sh
xattr -dr com.apple.quarantine /Applications/Decache.app
```

## Build from source

Requires Xcode 16 and macOS 14 or later.

```sh
brew install xcodegen && xcodegen && open Decache.xcodeproj
```

Tests: `swift test`.

## Command line

```sh
brew install --cask filipebatista/tap/decache-cli   # command only; or from source: make install
```

If macOS blocks `decache` the first time, run `xattr -dr com.apple.quarantine "$(which decache)"`, or allow it under System Settings → Privacy & Security → Open Anyway.

```sh
decache            # lists what it would remove
decache --apply    # removes it (add --trash to use the Trash)
```

`decache --help` shows every option.

## License

[Apache License 2.0](LICENSE). © 2026 Filipe Baptista.
If you redistribute Decache or build on it, keep the [NOTICE](NOTICE) file with it.
