# Christmas Desktop (macOS)

Menu-bar app (🎄) that adds snow with a snowplow, swinging ornaments, Santa water reminders,
a Christmas screensaver and a hanging Santa on a rope that swings and sings.

## Build
    ./build.sh            # -> build/ChristmasDesktop-<version>.zip

Requires Xcode command line tools (`swiftc`). Version lives in `Info.plist` (CFBundleShortVersionString).

## Files
- `main.swift` – the whole app
- `*.png` – artwork loaded at runtime (copied into the .app by build.sh)
- `santa2d_backup/` – original 2D walking-Santa pieces (current pieces are the 3D renders)
- `gen_pieces.py` – script that cut the original 2D rig pieces

## Install on a Mac (once per person)
1. Download `ChristmasDesktop.zip` from the latest release:
   https://github.com/vijaisweans/christmas-desktop/releases/latest
2. Unzip and drag **ChristmasDesktop.app** into **Applications**.
3. First launch: macOS warns the app isn't from the App Store. Right-click the app > Open > Open
   (or System Settings > Privacy & Security > Open Anyway). See `READ ME FIRST.txt`.
4. 🎄 > "Start at login: ON" so it runs every day.

## Ship an update to everyone
1. Change the code, bump `CFBundleShortVersionString` in `Info.plist` (e.g. 1.5 -> 1.6), commit.
2. `./release.sh "What changed"`

Installed copies check 30 s after launch and every 3 hours, then download the new version,
replace themselves and relaunch. Anyone can also use 🎄 > "Check for updates…".
Settings (on/off switches) are kept across updates.
