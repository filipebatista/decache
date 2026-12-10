#!/bin/sh
# The one place to change the version.
#   scripts/set-version.sh             # print the current version
#   scripts/set-version.sh 1.0.1-beta  # set it everywhere
#   scripts/set-version.sh --check     # fail if any copy disagrees with VERSION (used in CI)
# Updates VERSION, project.yml (MARKETING_VERSION) and the Homebrew templates.
# Then commit those files and tag v<version>; the release workflow refuses a mismatched tag.
set -eu
cd "$(dirname "$0")/.."

if [ $# -eq 0 ]; then
  cat VERSION
  exit 0
fi

if [ "$1" = "--check" ]; then
  V="$(tr -d '[:space:]' < VERSION)"
  status=0
  grep -q "MARKETING_VERSION: \"$V\"" project.yml || { echo "project.yml does not say $V" >&2; status=1; }
  for f in Homebrew/decache.rb Homebrew/decache-cli.rb; do
    grep -q "^  version \"$V\"" "$f" || { echo "$f does not say $V" >&2; status=1; }
  done
  grep -q "/v$V/decache-$V-macos\.zip" Homebrew/decache-cli.rb || { echo "Homebrew/decache-cli.rb url does not say $V" >&2; status=1; }
  [ $status -eq 0 ] && echo "All version copies say $V."
  exit $status
fi

NEW="$1"
if ! printf '%s\n' "$NEW" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$'; then
  echo "error: version must look like 1.2.3 or 1.2.3-beta (got '$NEW')" >&2
  exit 1
fi

printf '%s\n' "$NEW" > VERSION
perl -pi -e "s/MARKETING_VERSION: \"[^\"]*\"/MARKETING_VERSION: \"$NEW\"/" project.yml
perl -pi -e "s/^  version \"[^\"]*\"/  version \"$NEW\"/" Homebrew/decache.rb Homebrew/decache-cli.rb
perl -pi -e "s|/v[^/]+/decache-[^/]+-macos\.zip|/v$NEW/decache-$NEW-macos.zip|" Homebrew/decache-cli.rb

echo "Version set to $NEW in VERSION, project.yml and Homebrew/."
echo "Commit those files, then tag v$NEW."
