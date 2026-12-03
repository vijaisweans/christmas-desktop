#!/bin/zsh
# Builds Christmas Desktop.app into build/ and a shareable zip.  Usage: ./build.sh
set -euo pipefail
cd "$(dirname "$0")"
APP=build/ChristmasDesktop/ChristmasDesktop.app
rm -rf build && mkdir -p "$APP/Contents/MacOS"
swiftc -O main.swift -o "$APP/Contents/MacOS/ChristmasDesktop"
cp Info.plist "$APP/Contents/Info.plist"
# runtime images (loaded from next to the executable)
cp orn_*.png sf_body.png sf_bodySad.png sf_armU.png sf_armL.png sf_armR.png \
   sp_torso.png sp_armNear.png sp_armFar.png sp_legNear.png sp_legFar.png \
   sp_lnT.png sp_lnS.png sp_lfT.png sp_lfS.png sp_anU.png sp_anL.png sp_afU.png sp_afL.png \
   hang_santa.png hang_rope.png screensaver_bg.png "$APP/Contents/MacOS/"
codesign --force --deep -s - "$APP"
cp "READ ME FIRST.txt" build/ChristmasDesktop/
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
(cd build && ditto -c -k --keepParent ChristmasDesktop "ChristmasDesktop-$VERSION.zip")
echo "Built build/ChristmasDesktop-$VERSION.zip"
