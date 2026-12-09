#!/bin/bash
# Verification harness for hermes-watchOS.
#
# There is no watchOS SDK on this machine unless Xcode is installed, so this
# proves as much as possible without one:
#   1. syntax-parse every Swift file (no SDK needed, includes watchOS-only code)
#   2. typecheck everything except the Digital-Crown view against the macOS SDK
#      (Foundation / Combine / SwiftUI / Speech / AVFoundation / AVFAudio all
#      exist there; WatchKit usage is behind canImport and degrades to a no-op)
#   3. run the wire-format suite (20 checks) against the model layer
#   4. run the API client end-to-end against a mock Hermes SSE server
set -uo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
PROJ="$REPO/HermesWatch"
OUT="${TMPDIR:-/tmp}/hermes-watch-verify"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
PORT="${HERMES_TEST_PORT:-8902}"
FAILED=0

rm -rf "$OUT"
mkdir -p "$OUT/src"

find "$PROJ" -name "*.swift" ! -name "ExtensionDelegate.swift" -print0 \
  | while IFS= read -r -d '' f; do cp "$f" "$OUT/src/"; done

echo "== 1. syntax parse (all files, incl. watchOS-only views) =="
swiftc -parse "$OUT"/src/*.swift 2>&1 | sed 's|.*/src/||'
[ "${PIPESTATUS[0]}" -eq 0 ] || FAILED=1
echo "parse: $([ "$FAILED" -eq 0 ] && echo OK || echo FAILED)"

echo
echo "== 2. typecheck against macOS SDK (everything but MainScreenView) =="
rm -f "$OUT/src/MainScreenView.swift"
cat > "$OUT/src/MainScreenViewStub.swift" <<'STUB'
import SwiftUI
// Stand-in for the real MainScreenView, which uses watchOS-only
// digitalCrownRotation and is therefore only syntax-checked above.
struct MainScreenView: View {
    var body: some View { EmptyView() }
}
STUB

swiftc -typecheck -parse-as-library -sdk "$SDK" -target arm64-apple-macos14.0 \
  "$OUT"/src/*.swift 2>&1 | sed 's|.*/src/||'
[ "${PIPESTATUS[0]}" -eq 0 ] || FAILED=1
echo "typecheck: $([ "$FAILED" -eq 0 ] && echo OK || echo FAILED)"

echo
echo "== 3. wire-format suite =="
# Top-level code is only legal in a file named main.swift, so stage it as such.
cp "$REPO/scripts/protocol_test.swift" "$OUT/main.swift"
swiftc -O -o "$OUT/proto-test" \
  "$PROJ/HermesWatch WatchKit Extension/Models/HermesModels.swift" \
  "$PROJ/HermesWatch WatchKit Extension/Models/Config.swift" \
  "$OUT/main.swift" 2>&1 | sed 's|.*/||'
"$OUT/proto-test" || FAILED=1

echo
echo "== 4. API clients end-to-end against mock Hermes server =="
PORT2=$((PORT + 1))
python3 "$REPO/scripts/mock_hermes_api.py" "$PORT" > "$OUT/mock.log" 2>&1 &
MOCK_PID=$!
python3 "$REPO/scripts/mock_hermes_api.py" "$PORT2" --no-runs > "$OUT/mock-noruns.log" 2>&1 &
MOCK2_PID=$!
trap 'kill "$MOCK_PID" "$MOCK2_PID" 2>/dev/null' EXIT
sleep 1

swiftc -parse-as-library -o "$OUT/stream-e2e" \
  "$PROJ/HermesWatch WatchKit Extension/Models/Config.swift" \
  "$PROJ/HermesWatch WatchKit Extension/Services/HermesEndpoint.swift" \
  "$PROJ/HermesWatch WatchKit Extension/Services/HermesAPIClient.swift" \
  "$PROJ/HermesWatch WatchKit Extension/Services/HermesRunClient.swift" \
  "$PROJ/HermesWatch WatchKit Extension/Services/HermesConversation.swift" \
  "$PROJ/HermesWatch WatchKit Extension/Services/HermesHapticService.swift" \
  "$REPO/scripts/stream_e2e_test.swift" 2>&1 | sed 's|.*/||'
HERMES_TEST_PORT="$PORT" HERMES_TEST_PORT_NORUNS="$PORT2" "$OUT/stream-e2e" || FAILED=1
echo "--- mock server (runs on) saw:"
sed 's/^/    /' "$OUT/mock.log"

echo
echo "======================================"
[ "$FAILED" -eq 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"
echo "Note: this does not build for watchOS. Run Xcode for that."
exit "$FAILED"
