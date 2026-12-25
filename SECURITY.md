# Security policy

## Supported versions

Only the latest release receives fixes. Right now that is 1.1.1-beta.

## Reporting a vulnerability

Please don't open a public issue for a security problem. Report it privately:

- Use GitHub's private reporting: https://github.com/filipebatista/decache/security/advisories/new

Include the Decache version, your macOS version, the steps to reproduce, and what you expected.
I'll acknowledge your report within a week and keep you updated until it's fixed. Credit is
given in the release notes unless you prefer otherwise.

## What's in scope

- Decache deleting or moving files outside the folders a cleanup item is about.
- Deleting something without the user confirming it, or skipping the safety re-check.
- Command injection through file names, settings or command-line arguments.
- Anything that runs with more privilege than the user's own account.

Out of scope: problems that need physical access to an unlocked Mac, and bugs in Docker, Xcode,
Gradle or other tools Decache calls, which should be reported to those projects.

## Verifying downloads

Release notes list the SHA-256 of the DMG and the command-line zip. Check them after downloading:

```sh
shasum -a 256 Decache-1.1.1-beta.dmg decache-1.1.1-beta-macos.zip
```

Builds that aren't signed with an Apple Developer ID are blocked on first launch. See the README
for how to allow them.
