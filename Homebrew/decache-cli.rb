# Homebrew cask for the `decache` command-line tool. Installs the prebuilt universal binary from
# the v<version> release (no compiling). Lives in github.com/filipebatista/homebrew-tap as
# Casks/decache-cli.rb; keep the two copies in step and set `version` and `sha256` from the release
# notes on each release. Install: brew install --cask filipebatista/tap/decache-cli
cask "decache-cli" do
  version "1.1.1-beta"
  sha256 "e6fb54699ec1c608a556f86c173793a02a643fdca63d9ab2e736967b5a5bc72b"

  url "https://github.com/filipebatista/decache/releases/download/v1.1.1-beta/decache-1.1.1-beta-macos.zip"
  name "Decache command-line tool"
  desc "Free disk space taken by Gradle, IDE, Kotlin/Native, Xcode and Docker leftovers"
  homepage "https://github.com/filipebatista/decache"

  depends_on macos: :sonoma

  binary "decache"

  caveats <<~EOS
    The build is not notarized. If macOS blocks the first run, allow it under
    System Settings → Privacy & Security, or run: xattr -dr com.apple.quarantine "$(which decache)"
  EOS
end
