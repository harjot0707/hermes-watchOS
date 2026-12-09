#!/bin/bash
# Build HermesWatch for watchOS from the command line.
#
#   scripts/build.sh              # unsigned device build (compile check)
#   scripts/build.sh signed       # device build using your Xcode signing settings
#   scripts/build.sh simulator    # watchOS simulator build (needs the runtime)
#
# The unsigned build is what CI/this repo can do without a Developer Team; it
# proves the code compiles and links against the real watchOS SDK.
set -uo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-unsigned}"
cd "$REPO"

if ! xcodebuild -version >/dev/null 2>&1; then
  echo "xcodebuild not available — install Xcode and run:"
  echo "  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
  exit 1
fi

# Keep the project in sync with project.yml (cheap, idempotent).
command -v xcodegen >/dev/null && xcodegen generate >/dev/null

case "$MODE" in
  unsigned)
    echo "== unsigned device build (arm64 + arm64_32) =="
    xcodebuild -project HermesWatch.xcodeproj -scheme HermesWatch \
      -sdk watchos -destination 'generic/platform=watchOS' \
      CODE_SIGNING_ALLOWED=NO build
    ;;
  signed)
    echo "== signed device build — requires a Team in Signing & Capabilities =="
    xcodebuild -project HermesWatch.xcodeproj -scheme HermesWatch \
      -destination 'generic/platform=watchOS' build
    ;;
  simulator)
    echo "== simulator build — requires a watchOS simulator runtime =="
    xcodebuild -project HermesWatch.xcodeproj -scheme HermesWatch \
      -destination 'platform=watchOS Simulator,name=Apple Watch Series 11 (46mm)' build
    ;;
  *)
    echo "usage: scripts/build.sh [unsigned|signed|simulator]"
    exit 2
    ;;
esac

STATUS=$?
if [ "$STATUS" -eq 0 ]; then
  APP=$(find "$HOME/Library/Developer/Xcode/DerivedData"/HermesWatch-*/Build/Products -maxdepth 2 -name "HermesWatch.app" 2>/dev/null | head -1)
  echo
  echo "BUILD SUCCEEDED"
  [ -n "$APP" ] && echo "app: $APP" && lipo -info "$APP/HermesWatch" 2>/dev/null
fi
exit "$STATUS"
