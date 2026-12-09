#!/usr/bin/env bash
# set_key.sh — generate the gitignored ConfigSecrets.swift.
#
# The watch app reads its bearer key and private LAN endpoints from
# ConfigSecrets.swift, which is generated locally and excluded from version
# control via .gitignore. Values come from the environment or are prompted for;
# nothing real is stored in this script or in the repository.
#
# Usage:
#   scripts/set_key.sh                       # prompt for anything not in the env
#   HERMES_GATEWAY_KEY=... scripts/set_key.sh
#   scripts/set_key.sh --force               # overwrite an existing file
#
# Env vars:
#   HERMES_GATEWAY_KEY             bearer key (gateway.api_server.key)
#   HERMES_TELEGRAM_INBOUND_TOKEN  Telegram bot token for the inbound relay
#   HERMES_TELEGRAM_OUTBOUND_TOKEN Telegram bot token for the outbound relay
#   HERMES_TELEGRAM_CHAT_ID        Telegram chat id for the relay
#   HERMES_LAN_HOST                Mac's LAN IP or .local name (no scheme/port)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

OUT="HermesWatch/HermesWatch WatchKit Extension/Models/ConfigSecrets.swift"

if [[ -f "$OUT" && "${1:-}" != "--force" ]]; then
  echo "Refusing to overwrite existing ConfigSecrets.swift."
  echo "Run with --force to regenerate (then double-check nothing changed that the app needs)."
  exit 1
fi

ask() {
  # ask ENV_VAR "prompt for" [required|optional]
  local name="$1" prompt="$2" required="${3:-required}" value
  value="${!name:-}"
  if [[ -n "$value" ]]; then
    echo "$prompt: using $name from the environment"
    return
  fi
  read -r -p "$prompt: " value
  if [[ -z "$value" ]]; then
    if [[ "$required" == optional ]]; then
      return # leave the variable empty; a Telegram token empty means disabled
    fi
    echo "error: $prompt is required"
    exit 1
  fi
  printf -v "$name" '%s' "$value"
}

ask HERMES_GATEWAY_KEY "Hermes gateway bearer key (gateway.api_server.key)"
ask HERMES_TELEGRAM_INBOUND_TOKEN "Telegram inbound bot token [enter=omit]" optional
ask HERMES_TELEGRAM_OUTBOUND_TOKEN "Telegram outbound bot token [enter=omit]" optional
ask HERMES_TELEGRAM_CHAT_ID "Telegram chat id [enter=omit]" optional
ask HERMES_LAN_HOST "Mac LAN address without scheme or port (e.g. 192.168.x.y or Mac-mini.local)"

# Optional: the Mac's tailnet address (used by the HermesPhone relay target).
TAILNET_LINE="// Set HERMES_TAILNET_HOST (100.x.y.z) to enable the phone's tailnet candidate."
ask HERMES_TAILNET_HOST "Mac tailnet address without scheme or port (100.x.y.z) [enter=skip]" optional
if [[ -n "${HERMES_TAILNET_HOST:-}" ]]; then
  TAILNET_LINE="// Tailnet address of the Mac, reachable from the phone (Tailscale runs there).
    static let tailnetAPIURL = \"http://$HERMES_TAILNET_HOST:8642\""
fi

HERMES_TELEGRAM_INBOUND_TOKEN="${HERMES_TELEGRAM_INBOUND_TOKEN:-}"
HERMES_TELEGRAM_OUTBOUND_TOKEN="${HERMES_TELEGRAM_OUTBOUND_TOKEN:-}"
HERMES_TELEGRAM_CHAT_ID="${HERMES_TELEGRAM_CHAT_ID:-}"

cat > "$OUT" <<EOF
// ConfigSecrets.swift — generated locally by scripts/set_key.sh, never committed.
//
// The bearer key and private endpoints live here so they are not in source or
// in git history. Regenerate after rotating gateway.api_server.key.

import Foundation

enum ConfigSecrets {

    // Bearer key for the Hermes gateway (gateway.api_server.key).
    static let apiKey = "$HERMES_GATEWAY_KEY"

    // LAN endpoints for the Mac services, tried in order by Config.apiBaseURLs.
    // Add a public HTTPS tunnel URL ahead of these if you funnel 8642 through
    // Tailscale or Cloudflare.
    static let lanAPIBaseURLs: [String] = [
        "http://$HERMES_LAN_HOST:8642",
        // Add more candidates here (e.g. an https:// tunnel URL or a
        // Mac-name.local fallback) by editing this generated file.

    // bridge/stt_server.py on the Mac: local Whisper (STT) and Piper (TTS).
    static let lanVoiceBridgeURL = "http://$HERMES_LAN_HOST:8643"

    // Legacy socket (dead on watchOS; kept so the disabled service compiles).
    static let legacySocketBaseURL = "ws://$HERMES_LAN_HOST:9377"

    $TAILNET_LINE

    // Telegram relay (away-from-home transport). Empty here means disabled.
    static let telegramInboundToken = "$HERMES_TELEGRAM_INBOUND_TOKEN"
    static let telegramOutboundToken = "$HERMES_TELEGRAM_OUTBOUND_TOKEN"
    static let telegramChatID = "$HERMES_TELEGRAM_CHAT_ID"
}
EOF

git check-ignore -q "$OUT" && ignored="correctly gitignored" || ignored="WARNING: NOT gitignored - add it to .gitignore!"
echo "Wrote $OUT ($ignored)."
echo "Never paste these values into a file that is tracked by git."
