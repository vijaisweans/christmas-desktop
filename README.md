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
