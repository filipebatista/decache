# Homebrew cask for the `decache` command-line tool. Installs the prebuilt universal binary from
# the v<version> release (no compiling). Lives in github.com/filipebatista/homebrew-tap as
# Casks/decache-cli.rb; keep the two copies in step and set `version` and `sha256` from the release
# notes on each release. Install: brew install --cask filipebatista/tap/decache-cli
cask "decache-cli" do
  version "1.1.0-beta"
  sha256 "1b7ca1ddebbd189054c5b05a983e79e97a6f4b91c7735351d62ce9c3aff4557a"

<<<<<<< HEAD
  url "https://github.com/filipebatista/decache/releases/download/v1.1.0-beta/decache-1.1.0-beta-macos.zip"
=======
  url "https://github.com/filipebatista/decache/releases/download/v1.0.0-beta/decache-1.0.0-beta-macos.zip"
>>>>>>> c9aff9ba6621bcd86baaa42ff4fe01c6ce282255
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
