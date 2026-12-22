#!/bin/sh
# Regenerate both sizes from the original vector with librsvg.
set -eu
cd "$(dirname "$0")/.."
assets=DuoRemote/Assets.xcassets
rsvg-convert docs/brand/distant-tap.svg -o "$assets/AppIcon.appiconset/icon-1024.png"
rsvg-convert -w 192 -h 192 docs/brand/distant-tap.svg -o "$assets/TapMark.imageset/tap-mark.png"
