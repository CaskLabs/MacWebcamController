#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Apply Webcam Preset
# @raycast.mode compact

# Optional parameters:
# @raycast.icon 📷
# @raycast.packageName MacWebcamController
# @raycast.argument1 { "type": "text", "placeholder": "Preset Name" }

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
  "$MWC" preset apply "$1"
else
  ENCODED="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$1")"
  open -g "macwebcamcontroller://preset/apply?name=${ENCODED}"
  echo "Triggered preset: $1"
fi
