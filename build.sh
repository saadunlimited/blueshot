#!/bin/bash
# Builds Blueshot.app into ./build. Pass --install to copy it to ~/Applications and launch it.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release 2>&1 | grep -vE "^\[[0-9]+/[0-9]+\]" || true
BIN=".build/release/Blueshot"
[ -x "$BIN" ] || { echo "build failed"; exit 1; }

APP="build/Blueshot.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Blueshot"
cp Resources/Info.plist "$APP/Contents/Info.plist"

ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
"$BIN" --write-iconset "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

# Sign with the stable local identity if present, so macOS keeps Screen Recording permission across
# rebuilds (an ad-hoc signature changes every build and macOS treats each build as a new app).
IDENTITY=$(security find-identity -p codesigning 2>/dev/null | awk '/"(Blueshot|Snapmark) Local Signing"/{print $2; exit}')
if [ -n "$IDENTITY" ]; then
    codesign --force --sign "$IDENTITY" --identifier io.github.saadunlimited.blueshot "$APP"
else
    echo "warning: 'Blueshot Local Signing' identity not found; ad-hoc signing (permission resets each build)"
    codesign --force --sign - --identifier io.github.saadunlimited.blueshot "$APP"
fi
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
    # Quiet install: never steals focus and never closes a Blueshot window you're using.
    DEST="$HOME/Applications/Blueshot.app"
    mkdir -p "$HOME/Applications"
    # Blueshot used to be called Snapmark. Retire the old copy once it's idle, so the two don't fight over shortcuts.
    OLD="$HOME/Applications/Snapmark.app"
    if [ -d "$OLD" ]; then
        if pgrep -x Snapmark >/dev/null; then
            if [ "$("$OLD/Contents/MacOS/Snapmark" --count-open-windows 2>/dev/null || echo 1)" != "0" ]; then
                echo "Snapmark (the old name) has a window open; close it and run this again to switch to Blueshot."
                exit 1
            fi
            pkill -x Snapmark; sleep 1
        fi
        mv "$OLD" "$HOME/.Trash/Snapmark-$(date +%Y%m%d%H%M%S).app"
        echo "Moved the old Snapmark.app to the Trash"
    fi
    rm -rf "$DEST.new" && cp -R "$APP" "$DEST.new" && rm -rf "$DEST" && mv "$DEST.new" "$DEST"
    if pgrep -x Blueshot >/dev/null; then
        OPEN=$("$BIN" --count-open-windows 2>/dev/null || echo 1)
        if [ "$OPEN" = "0" ]; then
            pkill -x Blueshot; sleep 1
            open -g "$DEST"          # -g: start in the background, keep focus where it is
            echo "Installed and restarted Blueshot in the background"
        else
            echo "Installed. Blueshot is in use ($OPEN window(s) open), so it was left alone;"
            echo "it switches to the new version by itself the next time it's idle."
        fi
    else
        open -g "$DEST"
        echo "Installed and started Blueshot in the background"
    fi
fi
