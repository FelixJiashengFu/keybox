#!/bin/bash
# Runs the debug app in its --ui-snapshot test mode on a throwaway data folder and saves the
# screenshots to ${1:-shots}. Exit status is the test result. Needs scripts/build-app.sh debug first.
set -uo pipefail
cd "$(dirname "$0")/.."

SHOTS="$(cd "$(dirname "${1:-shots}")" && pwd)/$(basename "${1:-shots}")"
mkdir -p "$SHOTS"
DATA="$(mktemp -d)" || exit 1

APP="$PWD/dist/debug/密钥匣.app"
if [[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ARCH:-}" == X64 ]]; then
  # On Intel runners, use the normal GUI launch path. open -W reports the launcher's
  # status, so also require a fresh success message from this specific run.
  echo "Launching the test app through Launch Services"
  open -n -W --stdout "$DATA/result.log" "$APP" --args --data "$DATA" --ui-snapshot "$SHOTS" &
else
  "$APP/Contents/MacOS/KeyBox" --data "$DATA" --ui-snapshot "$SHOTS" &
fi
PID=$!
( sleep 300; kill "$PID" 2>/dev/null ) &
GUARD=$!
wait "$PID"
CODE=$?
kill "$GUARD" 2>/dev/null
if [[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ARCH:-}" == X64 ]]; then
  cat "$DATA/result.log"
  grep -q 'UI 冒烟测试全部通过' "$DATA/result.log" || CODE=1
fi
# Only upload the app's own synthetic test windows, never the desktop or crash dumps.
rm -rf "$DATA"
exit "$CODE"
