#!/bin/bash
# Runs the debug app in its --ui-snapshot test mode on a throwaway data folder and saves the
# screenshots to ${1:-shots}. Exit status is the test result. Needs scripts/build-app.sh debug first.
# On a personal Mac pass --skip-clipboard as the second argument to leave the clipboard alone.
set -uo pipefail
cd "$(dirname "$0")/.."

SHOTS="$(cd "$(dirname "${1:-shots}")" && pwd)/$(basename "${1:-shots}")"
mkdir -p "$SHOTS"
DATA="$(mktemp -d)" || exit 1

APP="$PWD/dist/debug/密钥匣.app"
"$APP/Contents/MacOS/KeyBox" --data "$DATA" --ui-snapshot "$SHOTS" ${2:+"$2"} &
PID=$!
( sleep 300; kill "$PID" 2>/dev/null ) &
GUARD=$!
wait "$PID"
CODE=$?
kill "$GUARD" 2>/dev/null
# Only upload the app's own synthetic test windows, never the desktop or crash dumps.
rm -rf "$DATA"
exit "$CODE"
