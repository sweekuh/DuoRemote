#!/bin/sh
# The opaque 1024 px Home Screen icon is the master for the in-app mark.
set -eu
cd "$(dirname "$0")/.."
assets=DuoRemote/Assets.xcassets
sips -z 192 192 "$assets/AppIcon.appiconset/icon-1024.png" \
    --out "$assets/TapMark.imageset/tap-mark.png"
