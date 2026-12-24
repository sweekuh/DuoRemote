#!/bin/bash
# Captures the iPhone screens for tools/store/shoot.js. Install a Debug build on a booted 6.9-inch simulator first.
#   tools/store/capture.sh <simulator id> <app bundle id> <out dir>
# StoreRenderTests makes the iPhone Duo and iPad ones.
set -euo pipefail
sim=$1 app=$2 out=$3
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$out"
xcrun simctl status_bar "$sim" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4

shot() { # name, desktop, launch arguments
  local name=$1 desktop=$2; shift 2
  xcrun simctl terminate "$sim" "$app" 2>/dev/null || true
  xcrun simctl launch "$sim" "$app" -hasSeenWelcome YES -demoDesktop "$here/desktop-$desktop.jpg" "$@" >/dev/null
  sleep 8
  xcrun simctl io "$sim" screenshot "$out/$name.png"
}

shot iphone-1 export -demoState observing -popupHelper NO -deckMode trackpad -demoPointer "{1480, 460}" -demoZoom
shot iphone-2 dialog -demoState observing -popupHelper YES -deckMode trackpad
shot iphone-3 code -demoState controlling -popupHelper NO -deckMode trackpad -demoPointer "{2040, 1180}" -demoZoom
shot iphone-4 code -demoState controlling -popupHelper NO -deckMode keyboard
xcrun simctl status_bar "$sim" clear
