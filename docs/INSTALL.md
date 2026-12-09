# Getting HermesWatch onto your Apple Watch

The app is **standalone** — no iPhone app, no companion process. The iPhone is only the delivery
pipe during install.

Status on this Mac: Xcode 27.2 with the watchOS 27.2 SDK is installed, the project **builds**
(`scripts/build.sh` → BUILD SUCCEEDED, fat `arm64 + arm64_64`), and there are **no signing
certificates yet** (`security find-identity` → 0 identities) and **no devices paired**.

## 1. Do you need Developer Mode?

| Device | Needed? | Why |
|---|---|---|
| Apple Watch | **Yes** | The app runs there. Apple: Developer Mode gates "building and running an app from Xcode" on iOS/iPadOS/**watchOS**/visionOS. |
| iPhone | Normally **no** | It never runs the app; it only carries the bundle to the watch. If Device Hub prompts while pairing, turn it on there too — it costs nothing. |

The only way to avoid Developer Mode entirely is to install a **distribution** build: TestFlight or
the App Store, which needs the paid Apple Developer Program (A$149/yr). There is no sideloading
route for watchOS.

### Turning it on (each needs a restart)
* **Watch**: Settings → Privacy & Security → **Developer Mode** → On → Restart → Tap **Turn On** →
  **Trust** → passcode.
* **iPhone** (only if prompted): Settings → Privacy & Security → → On → Restart → **Enable** →
  passcode.

## 2. Signing (one-time, in Xcode)

1. Xcode → Settings → Accounts → **+** → Apple ID.
2. Open `HermesWatch.xcodeproj` → select the **HermesWatch** target → *Signing & Capabilities*.
3. Tick *Automatically manage signing*, pick your **Personal Team**.
   Xcode then creates the development certificate (this is why `find-identity` shows zero until
   you do it once).
4. Bundle id is `com.hs.hermes.watch`. If Xcode says it is taken, change it to
   `com.<yourname>.hermes.watch` (edit `project.yml`, then `xcodegen generate`).

## 3. Configure the app

The app reads its gateway key and LAN endpoints from `ConfigSecrets.swift`, a
file generated locally and **gitignored** — no keys or home-network addresses
end up in the repository. Generate it with:

```bash
scripts/set_key.sh
```

The script prompts for (or takes from the environment) the bearer key, the
Telegram relay tokens (optional), and the Mac's LAN host, then writes the
secrets file. To change the endpoints later, run `scripts/set_key.sh --force`
or edit the generated file.

```swift
// ConfigSecrets.swift (gitignored — what set_key.sh writes)
static let apiKey = "<gateway.api_server.key>"
static let lanAPIBaseURLs: [String] = ["http://192.168.x.y:8642", ...]
```

For use away from home, add a public HTTPS tunnel URL ahead of the LAN ones
(Tailscale Funnel or Cloudflare Tunnel fronting port 8642).

## 4. Server side (on the Mac)

```yaml
# ~/.hermes/config.yaml
gateway:
  api_server:
    enabled: true
    port: 8642
    host: 0.0.0.0        # non-loopback bind requires the key
    key: "<long random string>"
```

```bash
hermes gateway restart
curl -H "Authorization: Bearer <key>" http://127.0.0.1:8642/v1/models
```

Allow 8642 through the macOS firewall, keep the Mac awake (`caffeinate -s`), and for use away from
home front it with `tailscale funnel --bg 8642`.

## 5. Build

```bash
scripts/build.sh              # unsigned device build — the compile check
scripts/build.sh signed       # after step 2, build with your team
scripts/build.sh simulator    # needs a watchOS simulator runtime (Xcode → Settings → Components)
```

The unsigned build proves compilation and linking against the real watchOS SDK, and outputs
`~/Library/Developer/Xcode/DerivedData/HermesWatch-*/Build/Products/Debug-watchos/HermesWatch.app`.

## 6. Put it on the watch — verified path

This is the exact sequence that worked on this Mac (Apple Watch Ultra, watchOS 26.6.1):

```bash
# 1. build, register the watch, mint cert + profile, sign
xcodebuild -project HermesWatch.xcodeproj -scheme HermesWatch \
  -destination 'platform=watchOS,id=<WATCH_UDID>' \
  -allowProvisioningUpdates build

# 2. install straight to the watch over the air
xcrun devicectl device install app --device <WATCH_UDID> \
  ~/Library/Developer/Xcode/DerivedData/HermesWatch-*/Build/Products/Debug-watchos/HermesWatch.app

# 3. launch it
xcrun devicectl device process launch --device <WATCH_UDID> com.hs.hermes.watch
```

Find `<WATCH_UDID>` with `xcrun devicectl list devices`. Watch unlocked, on its charger, phone nearby.

**Prerequisite discovered the hard way:** `Info.plist` must contain `WKWatchOnly` **or**
`WKRunsIndependentlyOfCompanionApp`, never both — the installer rejects the pair with
`WatchOnlyAndRunsIndependentlyNotAllowed` (error 138).

Xcode's ⌘R with the watch as destination does the same thing, plus live debugging.

### Troubleshooting

| Symptom | Fix |
|---|---|
| "No devices found" / empty Device Hub | Cable + unlock + Trust; same Wi-Fi; macOS may ask to install device support. |
| Watch not in the destination list | Developer Mode on the watch, watch unlocked, phone unlocked and nearby. |
| "Untrusted Developer" | iPhone → Settings → General → VPN & Device Management → trust your certificate; re-run. |
| "No signing certificate / team" | Step 2 was skipped. Pick the Team. |
| Installs, then "Can't reach Hermes" | §4: gateway running, key matches, port open, Mac awake, URL is the LAN IP — never `localhost`. |
| Free Apple ID: app stops launching after ~7 days | Expected; re-run from Xcode to renew (or use the paid program). |

## 7. How you actually talk to it

watchOS ships **no Speech framework** — `SFSpeechRecognizer` does not exist on the watch (the
watchOS 27.2 SDK contains AVFoundation and WatchKit, not Speech; linking it fails). Apple's
supported path for speech-to-text inside a watch app is the **system keyboard's dictation**.

So the Talk screen opens the keyboard automatically (`Config.autoFocusInput`): tap the mic on the
keyboard and talk, or type. Text goes to Hermes, the reply streams back and is spoken with
`AVSpeechSynthesizer`, which *is* on the watch and runs offline.

If you want hands-free "raise wrist and just talk", the route is recording audio on the watch and
POSTing it to Hermes' STT (`/api/audio/transcribe`, or your own Whisper on the Mac). That is not
built yet.

## 8. What the screens do

| Crown position | Screen | Behaviour |
|---|---|---|
| 1 | Talk | keyboard dictation → prompt → streamed reply → spoken aloud |
| 2 | Face | Hermes mark animating idle / thinking / speaking / needs-approval |
| 3 | Session | green / blue / red status, **Approve** and **Deny** when Hermes asks |
| 4 | Profile | active Hermes profile |
