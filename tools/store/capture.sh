#!/bin/bash
# Captures the app's demo screens from a booted simulator, for tools/store/shoot.js.
#   tools/store/capture.sh iphone|duo|ipad <simulator id> <app bundle id> <out dir> [display]
# Install a Debug build first. The Duo has to be unfolded, and iPad 2 and Duo 3 turned to landscape.
set -euo pipefail
kind=$1 sim=$2 app=$3 out=$4 display=${5:-}
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$out"
xcrun simctl status_bar "$sim" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4

shot() { # name, desktop, launch arguments
  local name=$1 desktop=$2; shift 2
  xcrun simctl terminate "$sim" "$app" 2>/dev/null || true
  xcrun simctl launch "$sim" "$app" -hasSeenWelcome YES -demoDesktop "$here/desktop-$desktop.jpg" "$@" >/dev/null
  sleep 8
  xcrun simctl io "$sim" screenshot ${display:+--display="$display"} "$out/$name.png"
}

case $kind in
  iphone)
    shot iphone-1 export -demoState observing -popupHelper NO -deckMode trackpad
    shot iphone-2 dialog -demoState observing -popupHelper YES -deckMode trackpad
    shot iphone-3 export -demoState controlling -popupHelper NO -deckMode trackpad -demoPointer "{1640, 420}" -demoZoom
    shot iphone-4 code -demoState controlling -popupHelper NO -deckMode keyboard ;;
  duo)
    shot duo-1 code -demoState controlling -popupHelper NO -deckMode trackpad -laptopDemo
    shot duo-2 export -demoState controlling -popupHelper NO -deckMode trackpad -laptopDemo -demoHoldCommand
    shot duo-3 code -demoState controlling -popupHelper NO -hardwareKeyboard ;;
  ipad)
    shot ipad-1 export -demoState controlling -popupHelper NO -deckMode trackpad
    shot ipad-2 code -demoState controlling -popupHelper NO -hardwareKeyboard ;;
esac
