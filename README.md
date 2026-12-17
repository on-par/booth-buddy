# Booth Buddy

A church production command center, all native Swift.

- **Booth Brain**: a macOS server that sits in the booth and talks to the gear on the local network: Behringer X32 / Midas M32 (OSC), ProPresenter (Network API), Blackmagic ATEM (control and state), and Planning Center Online Services.
- **Booth Buddy**: a SwiftUI iPhone app that connects to Booth Brain for service flow, audio, talkback, and booth chat.

Shared code lives in the `BoothKit` Swift package; the apps are thin shells on top of it.

No credentials live in this repo. Planning Center and other service credentials are entered at runtime on the Mac running Booth Brain.

## Quick start (no church hardware needed)

Requirements: Xcode 16 or later with the iOS platform installed. Nothing else: no package resolution, no generation step.

1. `git clone` (or `git pull`) this repo and open `BoothBuddy.xcodeproj`.
2. Choose the **BoothBrain** scheme and **My Mac**, then press Run. The first launch writes a config with every simulator on. Allow the Local Network prompt (and Microphone, if asked).
3. Choose the **BoothBuddy** scheme and your iPhone, then press Run.
   - The first time, open the BoothBuddy target, then **Signing & Capabilities**, and pick your team. Or copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (gitignored) and set `DEVELOPMENT_TEAM`.
   - Allow the Local Network prompt on the phone. The phone finds Booth Brain over Bonjour and pairs automatically in sim mode (code `000000`).
4. The phone and the Mac must be on the same Wi-Fi with no client isolation. If Bonjour is blocked, type the Mac's IP address on the connect screen.

Headless Brain (Terminal, useful for testing): `swift run --package-path Packages/BoothKit boothbrain --sim`

Flags: `--sim`, `--code <6 digits>`, `--port 7777`, `--http-port 7778`, `--ptt-max <sec>`, `--config <path>`, `--verbose`.

Smoke test (boots a sim Brain and runs every end-to-end case, including all talkback interlocks): `scripts/smoke.sh`

Fresh-clone build check of the current commit: `scripts/fresh-clone-check.sh`

## Repo layout

```
Apps/BoothBuddy/          iOS app shell (Info.plist, assets, @main)
Apps/BoothBrain/          macOS app shell
Packages/BoothKit/        all logic
  BoothProtocol           shared wire models, JSON codec, binary audio frame format
  BoothSupport            shared logging, PCM16, OSC codec, monotonic clock
  BoothTransport          shared WebSocket client (Network.framework)
  BoothDesign             shared dark booth design tokens and SwiftUI components
  BoothBrainCore          Brain: server, X32, ProPresenter, PCO, ATEM, lighting, audio, talkback guard, chat, flight recorder
  BoothBuddyKit           iPhone: store, connection, audio and PTT, screens
  boothbrain / boothsmoke CLI Brain and end-to-end smoke client
Config/                   xcconfigs and an example Brain config
project.yml               XcodeGen spec; BoothBuddy.xcodeproj is generated from it and committed
```

`BoothBrainCore` and `BoothBuddyKit` never depend on each other; anything both need lives in a shared module. A future On PAR app adds `Apps/<App>` and, if needed, a new package under `Packages/`. Run `xcodegen generate` only when you add an app target; adding source files never changes the project.

## Safety model (talkback)

Booth Brain alone decides whether talkback is open. `TalkbackGuard` is the only code allowed to open the console strip or the Brain audio gate.

- **S1 Force-mute:** at boot (before any phone can connect), on console reconnect and on shutdown, the Brain mutes the talkback strip, turns all its sends off, clears LR and mono, and reads back.
- **S2 Release:** releasing Talk closes the audio gate first, then mutes the console and reads back.
- **S3 Heartbeat:** the phone sends a heartbeat every 250 ms. 750 ms of silence closes talkback.
- **S4 Disconnect:** a socket loss closes talkback immediately.
- **S5 Max duration:** 30 s by default (monotonic clock). A fresh press is needed to reopen.
- **S6 Mains block:** there is no mains target. Before opening, the strip's and each target bus's LR and mono assigns are checked; any that are on (or any query timeout) deny the press. A change to on while open closes it.
- **S7 Read-back:** "on air" is published only after the console confirms the unmute within 250 ms. The phone shows "on air" only from that confirmed state.
- **S8 Double gate:** the Brain audio gate plus the console mute. The audio gate always closes first.
- **S9 Single talker:** a second talker is denied. Console offline means deny.
- **S10 Disarmed:** with a real console configured, talkback ships disarmed (`talkback.armed: false`).
- **S11 No speaker leak:** listen-in refuses to play through the phone speaker; it needs headphones or AirPods.

If the console cannot confirm a mute, every phone gets a critical alert: "TALKBACK MAY BE OPEN — mute the talkback strip on the console". If Booth Brain crashes while talkback is open, the strip stays open (silent) until the Brain restarts.

## Configuration

Config lives outside the repo at `~/Library/Application Support/BoothBrain/config.json`. It is written on first launch with every simulator on. See `Config/brain.config.example.json` for every key. All IPs in this repo are placeholders (`192.0.2.x`).

- `sim.*`: per-integration simulators. With any real integration enabled, the Brain generates a random 6-digit pairing code, saves it in the config and shows it in its window and log.
- `mixer`: X32/M32 host and port 10023, and the channels to show (`ch`, `role`).
- `talkback`: `strip` (e.g. `ch/32` or `auxin/07`), `armed`, `maxSeconds`, `heartbeatTimeoutMs`, `targets` (`id`, `name`, `detail`, `buses`), `outputDeviceUID`, `outputChannel`. Set `enabled: false` to force-disable talkback.
- `listen`: `inputDeviceUID` and the mixes (`id`, `name`, 1-based `left`/`right` input channels).
- `propresenter`: host and port of the ProPresenter Network API.
- `pco`: `serviceTypeId` and optional `planId`. The Planning Center app id and secret go in the Brain's Settings window (stored in the Keychain) or the `PCO_APP_ID` / `PCO_SECRET` environment variables for the CLI.
- `atem`: host and `mode` (`native`, `sim`, `off`).
- `lighting`: OSC host and port (Lightkey default 21600), cue list (`id`, `name`, `subtitle`, `address`, `args`) and `nextAddress`. Status is always "last sent", never confirmed.

## Sunday hardware checklist

1. Console is an X32 or M32 (Wing is not supported yet). `/xremote` serves at most four clients; count the existing iPad and editor apps.
2. Audio into the Brain Mac (USB card or Dante Virtual Soundcard). Patch the FOH, Broadcast and Band IEM mixes to card outputs and set `listen.mixes`.
3. Patch a card-return channel to a dedicated talkback strip. It must not be assigned to LR or mono, and its sends must go to in-ear buses only. Set `talkback.strip`, the target buses and the output device and channel.
4. Keep talkback disarmed until the routing is tested on site with nobody wearing in-ears. Then set `talkback.armed: true`.
5. ProPresenter: enable the Network API and set its host and port.
6. Planning Center: a Personal Access Token, the service type id, and PCO Live control permission for that user.
7. ATEM: give it a fixed IP. The protocol is read-only here and firmware-sensitive.
8. Lighting: confirm the software's OSC addresses and port.
9. On the Brain Mac: allow Local Network, Microphone and firewall prompts, and prevent sleep (the Brain also holds a no-idle-sleep assertion). Ad-hoc signing may re-prompt after rebuilds.
10. A free Apple ID build on the iPhone expires after 7 days.
