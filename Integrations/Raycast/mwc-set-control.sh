#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Set Webcam Control
# @raycast.mode compact

# Optional parameters:
# @raycast.icon 🎛️
# @raycast.packageName MacWebcamController
# @raycast.argument1 { "type": "text", "placeholder": "Control (e.g. brightness)" }
# @raycast.argument2 { "type": "text", "placeholder": "Value (e.g. 75, +10, 50%)" }

set -euo pipefail

resolve_mwc() {
  if command -v mwc >/dev/null 2>&1; then
    command -v mwc
  elif [ -x "/usr/local/bin/mwc" ]; then
    echo "/usr/local/bin/mwc"
  elif [ -x "$HOME/.local/bin/mwc" ]; then
    echo "$HOME/.local/bin/mwc"
  elif [ -x "/Applications/MacWebcamController.app/Contents/MacOS/mwc" ]; then
    echo "/Applications/MacWebcamController.app/Contents/MacOS/mwc"
  fi
}

MWC="$(resolve_mwc || true)"
if [ -n "$MWC" ]; then
  "$MWC" set "$1" "$2" --disable-auto
else
  CTL="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$1")"
  VAL="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$2")"
  open -g "macwebcamcontroller://control/set?control=${CTL}&value=${VAL}&disableAuto=true"
  echo "Set $1 to $2"
fi
