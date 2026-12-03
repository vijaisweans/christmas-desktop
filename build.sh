#!/bin/zsh
# Builds Christmas Desktop.app into build/ and a shareable zip.  Usage: ./build.sh
set -euo pipefail
cd "$(dirname "$0")"
APP=build/ChristmasDesktop/ChristmasDesktop.app
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O main.swift -o "$APP/Contents/MacOS/ChristmasDesktop"
cp Info.plist "$APP/Contents/Info.plist"
# runtime images (loaded from next to the executable)
cp orn_*.png hang_santa.png hang_rope.png screensaver_bg.png "$APP/Contents/Resources/"
cp -R santa_gif "$APP/Contents/Resources/"     # water-reminder Santa frames (made by tools/enhance_gif.py)
codesign --force --deep -s - "$APP"
codesign --verify --deep --strict "$APP"       # fail the build if the signature is not intact
cp "READ ME FIRST.txt" build/ChristmasDesktop/
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
(cd build && ditto -c -k --norsrc --noextattr --keepParent ChristmasDesktop "ChristmasDesktop-$VERSION.zip")
echo "Built build/ChristmasDesktop-$VERSION.zip"
