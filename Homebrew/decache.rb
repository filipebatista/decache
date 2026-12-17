# Homebrew cask for the Decache app. Lives in github.com/filipebatista/homebrew-tap as
# Casks/decache.rb; keep the two copies in step and set `version` and `sha256` from the release
# notes on each release. Install: brew install --cask filipebatista/tap/decache
# Installing it also installs the `decache` command-line tool (Formula/decache-cli.rb).
cask "decache" do
  version "1.1.0-beta"
  sha256 "8fe26d78e3e56608a9f2eafa47817615053d1f33920880b02347981a66785d50"

  url "https://github.com/filipebatista/decache/releases/download/v#{version}/Decache-#{version}.dmg"
  name "Decache"
  desc "Disk cleaner for Android, Kotlin Multiplatform and iOS developers"
  homepage "https://github.com/filipebatista/decache"

  depends_on cask: "filipebatista/tap/decache-cli"
  depends_on macos: :sonoma

  app "Decache.app"

  zap trash: [
    "~/Library/Application Support/Decache",
    "~/Library/Logs/Decache",
  ]

  caveats <<~EOS
    If this release is not signed with a Developer ID, macOS blocks the first launch.
    Open Decache once, then go to System Settings → Privacy & Security and click
    "Open Anyway" next to the Decache message (macOS 15 no longer offers this via right-click → Open).

    To scan and clean everything, Decache may need Full Disk Access:
    System Settings → Privacy & Security → Full Disk Access.
  EOS
end
