#!/bin/bash
# Wait for the watch to become reachable, then build, install and launch.
# Started because the device was asleep mid-install; it removes the timing problem.
#
# Machine-specific values come from the environment (never hard-coded in this
# committed file): WATCH_UDID (xcrun devicectl list devices) and, optionally,
# WATCH_BUNDLE.
set -uo pipefail

UDID="${WATCH_UDID:-}"
BUNDLE="${WATCH_BUNDLE:-com.hs.hermes.watch}"
PROJECT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG="/tmp/watch-install-retry.log"
MAX_ATTEMPTS=60          # 60 × 45 s ≈ 45 minutes
SLEEP=45

if [[ -z "$UDID" ]]; then
  echo "Set WATCH_UDID first (xcrun devicectl list devices)." >&2
  exit 1
fi

: > "$LOG"

reachable() {
  xcrun devicectl device info details --device "$UDID" >/dev/null 2>&1
}

for attempt in $(seq 1 "$MAX_ATTEMPTS"); do
  printf '[%s] attempt %d: probing\n' "$(date +%H:%M:%S)" "$attempt" >> "$LOG"

  if reachable; then
    printf '[%s] device reachable — building\n' "$(date +%H:%M:%S)" >> "$LOG"

    cd "$PROJECT" || exit 1
    xcodegen generate >> "$LOG" 2>&1

    if xcodebuild -project HermesWatch.xcodeproj -scheme HermesWatch \
        -destination "platform=watchOS,id=$UDID" \
        -allowProvisioningUpdates build >> "$LOG" 2>&1; then
      echo "BUILD_EXIT=0" >> "$LOG"

      APP=$(find "$HOME/Library/Developer/Xcode/DerivedData/HermesWatch-"*/Build/Products/Debug-watchos \
            -maxdepth 1 -name "HermesWatch.app" 2>/dev/null | head -1)

      if xcrun devicectl device install app --device "$UDID" "$APP" >> "$LOG" 2>&1; then
        echo "INSTALL_EXIT=0" >> "$LOG"
        sleep 3
        xcrun devicectl device process launch --device "$UDID" "$BUNDLE" >> "$LOG" 2>&1 \
          && echo "LAUNCH_EXIT=0" >> "$LOG"
        xcrun devicectl device info apps --device "$UDID" 2>&1 | grep -i "hermes " >> "$LOG"
        echo "DONE" >> "$LOG"
        exit 0
      fi
      echo "INSTALL_FAILED" >> "$LOG"
    else
      echo "BUILD_FAILED" >> "$LOG"
    fi
  fi

  sleep "$SLEEP"
done

echo "GAVE_UP — watch never became reachable" >> "$LOG"
exit 1
