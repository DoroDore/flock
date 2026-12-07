#!/bin/zsh
# Builds Flock (Release) and installs it as /Applications/Flock.app, then
# opens it. The copy in Applications is the one to keep running day to day
# (and the only one that can open at login); Debug builds from Xcode or
# `xcodebuild` stay in build/ for development.
#
# Usage: scripts/install.sh
set -euo pipefail
cd "${0:A:h}/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

xcodegen generate -q
mkdir -p build/release
log=build/release/install.log
echo "Building Flock (Release)…"
# xcodebuild is chatty (and logs unrelated plugin errors): keep its output
# in a log, and show it only if the build fails.
if ! xcodebuild -project Flock.xcodeproj -scheme Flock -configuration Release \
     -derivedDataPath build/release build > "$log" 2>&1; then
  grep -E "error:" "$log" | head -20 >&2 || tail -30 "$log" >&2
  echo "Build failed; full log in $log" >&2
  exit 1
fi
built=build/release/Build/Products/Release/Flock.app

# Quit whichever Flock is running (it puts back any parked windows first).
if pgrep -xq Flock; then
  osascript -e 'quit app "Flock"' || true
  for _ in {1..50}; do pgrep -xq Flock || break; sleep 0.1; done
  if pgrep -xq Flock; then
    echo "Flock didn't quit; quit it from the menu bar and run this again." >&2
    exit 1
  fi
fi

rm -rf /Applications/Flock.app
ditto "$built" /Applications/Flock.app
open /Applications/Flock.app
echo "Installed /Applications/Flock.app"
