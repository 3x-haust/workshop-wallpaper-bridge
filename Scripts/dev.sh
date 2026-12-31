#!/usr/bin/env bash
# Runs a debug copy of the app next to the installed one and relaunches it on every save.
# Its library is a copy-on-write clone in .tmp/dev, so the real library is never written.
# Applying a wallpaper still changes the real desktop.
# --background keeps the window behind the desktop; "Open Settings" in its menu shows it.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEV="$ROOT/.tmp/dev"
APP="$DEV/WWB Dev.app"
DATA="Library/Application Support/WorkshopWallpaperBridge"
RESOURCES="WorkshopWallpaperBridge_WorkshopWallpaperBridgeApp.bundle"
INSTALLED="/Applications/Workshop Wallpaper Bridge.app/Contents/Resources"
STAMP="$DEV/stamp"
PID=""
BACKGROUND=0
if [ "${1:-}" = "--background" ]; then BACKGROUND=1; fi

cd "$ROOT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$DEV/home/Library/Preferences"

if [ ! -d "$DEV/home/$DATA" ]; then
  mkdir -p "$DEV/home/$DATA"
  if [ -f "$HOME/$DATA/library.json" ]; then
    cp -cR "$HOME/$DATA/Assets" "$DEV/home/$DATA/Assets"
    python3 - "$HOME/$DATA/library.json" "$DEV/home/$DATA" <<'PY'
import re, sys
source, target = sys.argv[1:]
text = open(source).read().replace("\\/", "/")
text = re.sub(r'"/[^"]*?/Library/Application Support/WorkshopWallpaperBridge/', lambda _: f'"{target}/', text)
open(f"{target}/library.json", "w").write(text)
PY
  fi
fi

# Start signed in: the saved Steam session is copied once, keeping its private permissions.
if [ ! -e "$DEV/home/$DATA/Steam" ] && [ -f "$HOME/$DATA/Steam/credentials.json" ]; then
  mkdir -m 700 "$DEV/home/$DATA/Steam"
  cp -p "$HOME/$DATA/Steam/credentials.json" "$DEV/home/$DATA/Steam/credentials.json"
fi

# Scenes need the user's own engine files; a copy-on-write clone keeps the originals out of reach.
if [ ! -e "$DEV/home/$DATA/wallpaper-engine-assets" ] && [ -d "$HOME/$DATA/wallpaper-engine-assets" ]; then
  cp -Rc "$HOME/$DATA/wallpaper-engine-assets" "$DEV/home/$DATA/wallpaper-engine-assets"
fi

for name in Steam Renderers; do
  if [ -d "$INSTALLED/$name" ]; then ln -sfn "$INSTALLED/$name" "$APP/Contents/Resources/$name"; fi
done

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>WWB Dev</string>
  <key>CFBundleIdentifier</key><string>dev.3xhaust.WorkshopWallpaperBridge.dev</string>
  <key>CFBundleName</key><string>WWB Dev</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleShortVersionString</key><string>0.0.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>
</dict></plist>
PLIST

stop() {
  if [ -n "$PID" ]; then kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null; PID=""; fi
}
trap 'stop; exit 0' INT TERM EXIT

# -O: startup decodes scene textures, which takes over 10 seconds unoptimized.
build_and_launch() {
  local started=$SECONDS
  touch "$STAMP"
  if ! swift build --product WorkshopWallpaperBridge -Xswiftc -O > "$DEV/build.log" 2>&1; then
    grep -E 'error:' "$DEV/build.log" | sort -u
    echo "build failed; keeping the running copy"
    return
  fi
  stop
  cp -c "$ROOT/.build/debug/WorkshopWallpaperBridge" "$DEV/next" && mv -f "$DEV/next" "$APP/Contents/MacOS/WWB Dev"
  rsync -a --delete "$ROOT/.build/debug/$RESOURCES" "$APP/Contents/Resources/"
  CFFIXED_USER_HOME="$DEV/home" WWB_DEV_LOCK="$DEV/app.lock" WWB_DEV_RELOAD="$1" WWB_DEV_BACKGROUND="$BACKGROUND" \
    "$APP/Contents/MacOS/WWB Dev" -automaticallyCheckForUpdates NO >> "$DEV/app.log" 2>&1 &
  PID=$!
  echo "$(date +%T) running (pid $PID, $((SECONDS - started))s)"
}

build_and_launch 0
while sleep 0.4; do
  if [ -n "$(find Sources Package.swift -type f -newer "$STAMP" -print -quit)" ]; then
    build_and_launch 1
  fi
done
