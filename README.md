# Hermes Watch

A wrist-first client for a Hermes agent running on a Mac. Talk to it, hear it
answer, and approve what it wants to do — without opening a phone.

Final state: **1.1 (8)**, one watchOS app + one iPhone companion, one Mac bridge.

## Transports

The app picks a path at request time, in this order:

    1  Mac on the LAN                http://192.168.x.x:8642  (fastest, home only)
    2  iPhone relay                  WatchConnectivity -> phone -> Mac over the tailnet
    3  nothing reachable             says so plainly, no hang

The iPhone app (`com.hs.hermes.phone`) holds the tailnet connection, so the watch
never needs one — watchOS has no Tailscale client and blocks raw sockets and
WebSockets (TN3135). Nothing on the Mac is published to the internet: no funnel,
and `pf` limits 8642/8643 to the LAN plus the tailnet range.

## Screens

    Talk     the face, one state word, one button. Tap, speak, done.
    Chat     the transcript, streaming, newest at the bottom, suggestions when empty.
    Agent    build + transport, profile/model/provider, voice settings, clear history.
             (Opened from the person icon; the name is "Agent", not "Profiles".)

Replies are spoken with the Mac's Piper voice when reachable (warm, offline on the
Mac) and fall back to the watch's own voice otherwise. `Text only` mutes speech
entirely while keeping voice input.

## Mac side

    Hermes API          :8642, bearer key (gateway.api_server)
    Voice bridge        :8643  /transcribe (Whisper) /speak (Piper) /info /voices
                        LaunchAgent ai.hermes.watchstt
    Sandbox             terminal.backend: docker (Colima VM, no host mounts)
    Firewall            /etc/pf.anchors/com.hermes.watch — LAN + tailnet only

The key lives in `ConfigSecrets.swift`, which is generated locally and gitignored;
it is not in source and not in git history.

## Build & install

    xcodegen generate
    xcodebuild -project HermesWatch.xcodeproj -scheme HermesWatch \
        -sdk watchos -destination 'generic/platform=watchOS' build
    xcrun devicectl device install app --device <WATCH_UDID> <HermesWatch.app>

`scripts/install-when-awake.sh` retries until the watch answers — CoreDevice's
Bluetooth channel to the watch fails intermittently ("Failed to complete operation
over Bluetooth within permitted time limit"), and toggling Mac Bluetooth clears it.

## What was removed

The original scaffold was never compiled: a fake `project.pbxproj`, a fictional
`ws://localhost:9377` protocol, duplicate types, and a WatchKit extension that
cannot coexist with a SwiftUI `@main` on watchOS 7+. Also removed since: the
Telegram relay (the Bot API cannot originate from a watch), the legacy socket
services, six obsolete screens, and the Telegram/scratch scripts.

## Not done

- `GET /v1/runs/{id}/events` instead of polling — would give first-token latency
  and approvals as events.
- One `HermesTransport` abstraction instead of three clients with their own
  timeouts and error strings.
- Approvals through the phone relay (LAN only today).
- Live state in the complication (needs an App Group, i.e. a paid account).
