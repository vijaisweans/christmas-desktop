#!/bin/zsh
# Publishes a new version to every installed copy.
#   1. bump CFBundleShortVersionString in Info.plist (e.g. 1.5 -> 1.6)
#   2. commit your changes
#   3. ./release.sh "What changed"
# Installed apps check every 3 hours (and 30 s after launch) and update themselves.
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
NOTES=${1:-"Christmas Desktop $VERSION"}
if gh release view "v$VERSION" >/dev/null 2>&1; then
  echo "v$VERSION is already released - bump the version in Info.plist first."; exit 1
fi
./build.sh
cp "build/ChristmasDesktop-$VERSION.zip" build/ChristmasDesktop.zip
printf '{"version": "%s"}\n' "$VERSION" > build/latest.json
git push origin HEAD
gh release create "v$VERSION" build/ChristmasDesktop.zip build/latest.json --title "Christmas Desktop $VERSION" --notes "$NOTES"
echo "Released v$VERSION - installed apps will update within 3 hours (or via 🎄 > Check for updates)."
