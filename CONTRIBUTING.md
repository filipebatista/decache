# Contributing to Decache

Thanks for helping. Decache deletes files on people's Macs, so changes get careful review.
Small, focused pull requests merge fastest.

## Ways to help

- **Report a bug or ask for a cleanup target:** open an issue with your macOS version and what
  Decache showed. For a missing cleanup, say what it is and where it lives.
- **Fix a bug or add a scanner:** open an issue first for anything larger than a small fix.

## Build and test

You need macOS 14 or later and Xcode 16 (Swift 6).

```sh
swift test                                  # engine, scanners and app model (no Xcode needed)
brew install xcodegen && xcodegen           # generate the app project
open Decache.xcodeproj
make install PREFIX=~/.local                # the decache command-line tool
```

Tests run against a temporary home folder with fake tools (`TempHome`, `FakeProcessRunner`).
They must never touch real paths.

## Where things are

- `Sources/DecacheCore`: the engine, scanners, the executor that deletes or moves to the Trash,
  and the settings.
- `Sources/DecacheAppModel`: app state that the SwiftUI app and the tests share.
- `App/Decache`: the SwiftUI app and menu bar.
- `Sources/decache`: the command-line tool.
- `Tests`: Swift Testing suites for all of the above.

To add a cleanup category, implement `CleanupScanner`, register it in `ScannerRegistry`, add
a `SectionID`, and cover it with a test that uses a temporary home folder.

## Rules for changes

- Nothing is removed without the user confirming it. A scan never deletes anything.
- Items that could lose work (uncommitted changes, images only you have) are never pre-selected.
- Re-check each item before removing it. Things may have changed since the scan.
- Keep the newest versions and active projects. Say why an item is kept.
- Don't shell out with string concatenation. Pass arguments as arrays.

## Pull requests

1. Branch from `main`.
2. Keep the change focused, and add or update tests.
3. Make sure `swift test` passes locally. CI runs the same checks on macOS and Linux.
4. Fill in the pull request template.

Use short imperative commit messages, for example "Skip worktrees with uncommitted changes".

## Versions

Maintainers change the version with `scripts/set-version.sh <version>`, commit the result,
and tag `v<version>`. The release workflow refuses a tag that doesn't match `VERSION`.

## Licence

Decache is licensed under the [Apache License 2.0](LICENSE). By contributing, you agree that
your contribution is licensed the same way. Keep the [NOTICE](NOTICE) file when you redistribute.
