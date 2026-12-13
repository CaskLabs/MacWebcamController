#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Auto Adjust & Lock Webcam
# @raycast.mode compact

# Optional parameters:
# @raycast.icon 🔒
# @raycast.packageName MacWebcamController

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
  "$MWC" auto-lock
else
  open -g "macwebcamcontroller://auto-lock"
  echo "Triggered Auto Adjust & Lock"
fi
