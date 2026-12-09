#!/bin/bash
# Switch the Hermes agent between the sandboxed container and the host Mac.
#
#   hermes-mode docker   safe default: Linux container, network + /workspace only
#   hermes-mode local    full Mac: your files, osascript, Xcode, Notes, iMessage…
#                        (approvals are then enforced — every gated command asks)
#
# Both modes are supervised by launchd, so the gateway comes back on its own.
set -euo pipefail

MODE="${1:-}"
case "$MODE" in
  docker|local) ;;
  *) echo "usage: hermes-mode {docker|local}"; exit 2 ;;
esac

hermes config set terminal.backend "$MODE" >/dev/null
launchctl kickstart -k "gui/$(id -u)/ai.hermes.gateway" >/dev/null 2>&1

for _ in $(seq 1 30); do
  sleep 1
  if [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 http://127.0.0.1:8642/v1/models)" = "401" ]; then
    echo "Hermes now running in '$MODE' mode"
    [ "$MODE" = "local" ] && echo "NOTE: the agent can touch your Mac. Gated commands will ask for approval on the watch."
    [ "$MODE" = "docker" ] && echo "NOTE: sandbox only — no access to your Mac's files, and approvals won't fire."
    exit 0
  fi
done

echo "gateway didn't come back up within 30s — check: tail -f ~/.hermes/logs/gateway.log"
exit 1
