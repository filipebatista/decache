# Homebrew formula for the `decache` command-line tool. Downloads the prebuilt universal binary
# attached to the v<version> release (no compiling). Copy into the tap's Formula/ folder and set
# `sha256` to the value listed in the release notes.
# Install:
#   brew install filipebatista/tap/decache-cli
class DecacheCli < Formula
  desc "Free disk space taken by Gradle, IDE, Kotlin/Native, Xcode and Docker leftovers"
  homepage "https://github.com/filipebatista/decache"
  url "https://github.com/filipebatista/decache/releases/download/v1.0.0-beta/decache-1.0.0-beta-macos.zip"
  version "1.0.0-beta"
  sha256 "1b7ca1ddebbd189054c5b05a983e79e97a6f4b91c7735351d62ce9c3aff4557a"
  license "Apache-2.0"

  depends_on macos: :sonoma

  def install
    bin.install "decache"
  end

  test do
    assert_match "usage: decache", shell_output("#{bin}/decache --help")
  end
end
