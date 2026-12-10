# Homebrew formula for the `decache` command-line tool. Downloads the prebuilt universal binary
# attached to the v<version> release (no compiling). Copy into the tap's Formula/ folder and set
# `sha256` to the value listed in the release notes.
# Install:
#   brew install filipebatista/tap/decache-cli
class DecacheCli < Formula
  desc "Free disk space taken by Gradle, IDE, Kotlin/Native, Xcode and Docker leftovers"
  homepage "https://github.com/filipebatista/decache"
  version "1.0.0-beta"
  url "https://github.com/filipebatista/decache/releases/download/v#{version}/decache-#{version}-macos.zip"
  sha256 "REPLACE_WITH_SHA256_FROM_RELEASE_NOTES"
  license "Apache-2.0"

  depends_on macos: :sonoma

  def install
    bin.install "decache"
  end

  test do
    assert_match "usage: decache", shell_output("#{bin}/decache --help")
  end
end
