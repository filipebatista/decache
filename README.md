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
Docker build cache, shows you everything it found, and removes only what you tick.

## Screenshots

These show sample data from Decache's demo mode, not a real scan.

<p align="center">
  <img src="docs/screenshots/results.jpg" width="720" alt="Results grouped by section, cleanable items first, with kept items folded under Show N kept">
</p>

<p align="center">
  <img src="docs/screenshots/clean-confirmation.jpg" width="480" alt="Confirmation sheet: Delete 49.2 GB, 16 items, cannot be undone">
  <img src="docs/screenshots/settings.jpg" width="300" alt="Settings window, General tab: Trash or delete right away, low-space warning, menu bar options">
</p>


## What it cleans

Gradle-unpacked IDEs · unused Gradle versions · Kotlin/Native toolchains · JetBrains caches ·
idle git worktrees · build output of inactive projects · npm/uv/pip/CocoaPods/Homebrew caches ·
Xcode DerivedData and DeviceSupport · stale Android emulators and system images · stale iOS
simulators · Docker build cache.

The newest versions and active projects are always kept.

## Safe by default

- A scan never deletes anything. You review, tick and confirm.
- Items that could cost you work, like worktrees with uncommitted changes, are never pre-selected.
- Choose **Move to the Trash** or **Delete right away**, per section.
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
