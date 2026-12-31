# Booth Buddy

A church production command center, all native Swift.

- **Booth Brain**: a macOS app that sits in the booth and talks to the gear on the local network: Behringer X32 / Midas M32 (OSC), ProPresenter (Network API), Blackmagic ATEM (state, plus switcher control that ships disarmed), lighting (Lightkey OSC, optional send-only MIDI) and Planning Center Online Services. Its single window is a backstage command center: Overview, Service, Slides, Audio, Switcher, Lights, Chat and Comms. The Audio panel is a console surface (bank bar, channel strips with LED meters and EQ previews, Main LR as the master) with a channel inspector for trim, low cut and EQ.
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

Flags: `--sim`, `--code <6 digits>`, `--port 7777`, `--http-port 7778`, `--ptt-max <sec>`, `--config <path>`, `--sim-port-base <n>`, `--allow-second-host`, `--verbose`.

Smoke test (boots a sim Brain and runs every end-to-end case, including all talkback interlocks and the command-policy checks): `scripts/smoke.sh`. `BB_PORT_BASE=<n> scripts/smoke.sh` moves every port so two checkouts can run it at once; `scripts/smoke.sh <case>` runs one case. The smoke Brain uses a throwaway config, never your real one.

Fresh-clone build check of the current commit: `scripts/fresh-clone-check.sh`

Headless Remote Console check against a running Host: `boothbrain --remote-check <host> [--port 7777] [--code <6 digits>]`

## Releasing

Mac DMG and iPhone TestFlight releases use `scripts/release.sh` (`doctor`, `mac`, `ios`). See [RELEASING.md](RELEASING.md).

## Booth topology

- **One Host per booth.** The Host is the BoothBrain app (or `boothbrain`) on the booth Mac. It alone talks to the console, ProPresenter, Planning Center, the switcher and lighting, and it alone owns Brain audio and talkback.
- **Remote Consoles.** Any other Mac runs the same BoothBrain app as a Remote Console: launch with `-bbRole remote` (optionally `-bbHost <host> -bbPort 7777 -bbCode <code>`), or pick a Host from the Bonjour list. A Remote Console is a WebSocket client with the `console` role. It never builds mixer, talkback or audio services, never promotes itself to Host, and greys out while disconnected.
- **Phones** connect to the Host as before (role `producer`). To pair a phone, click **Pair iPhone** in the Host's status bar and scan the QR code with Booth Buddy (or the Camera app). The code holds only `boothbuddy://pair?host=&port=&code=&name=` (the 6-digit pairing code, never a secret); the same code and address are shown for manual entry. The phone accepts a link only for a LAN host (private or link-local IP, or a `.local` name), and a link opened from outside the app (Camera, Safari, Messages) always asks before it connects or switches Brains.
- **iPhone layout.** Once connected the phone has five tabs: **Live** (PCO hero, ProPresenter, switcher and lighting status, Live strips), **Audio**, **Room** (Lightkey scenes, switcher, full ProPresenter), **Booth** (rundown, team, flight recorder) and **Chat**. Live and Audio carry the comms row (Listen In, Hold to Talk, and a Clear Solo bar while any console solo is on). `-bbRoute audio|room|serviceFlow|chat` opens a tab at launch.
- **Chat.** Chat has its own tab on the phone and in the Mac sidebar. It opens on the **Booth** channel, which everyone connected sees. Beside it are direct messages with each phone or console that is online or has history today. Unread counts show on the Chat tab and on each channel. History is saved on the Host in `chat-YYYY-MM-DD.jsonl`.
- **Audio tab.** A Quick | Mixer toggle (remembered per phone) and a Main LR pill sit under the title; Refresh Names is the icon button beside it. **Quick** is the listen source, the configured channels (solo, mute with a confirm, rename) and the Talkback card. **Mixer** is a banked surface: Ch 1-8, 9-16, 17-24, 25-32, Aux 1-8, Bus 1-8, 9-16, DCA 1-8 and Mute Grps (amber dot while any group is muted). Portrait shows four strips per page (swipe or tap 1-4 / 5-8); landscape shows all eight with a compact top row and its own compact tab row and dock. Each strip looks like a console channel: a backlit scribble strip (CH 01, AUX 3, BUS 12, DCA 4 and a two-line name; long-press renames Ch 1-32), an EQ response preview and trim readout on inputs and aux, a fader with a dB scale beside a segmented LED meter (green to amber, never red; no meter on DCAs), an LCD dB readout, S (solo) and M (instant mute, no confirm). Tapping an input or aux scribble strip opens the channel view: trim, low cut, and a 4-band EQ curve with draggable bands plus type, frequency, gain and Q knobs (view only without `mixer.processing`). Faders never jump to a tap: a drag starts only on the thumb, moves relative to the grab point, locks after 6 pt vertical (10 pt sideways goes to the page swipe), and holding still 0.4 s or drifting 40 pt sideways switches to fine (1/4) movement. The X32 taper puts 0 dB at 0.75. Drags send at most 25 times a second, then the exact final value; a refused write snaps back to the board value with an amber notice. Strips dim to 45% while offline and meters go dark after 3 s without levels. Without `mixer.full` (see Devices) a phone sees aux, buses, DCA faders and mute groups read-only. Mute groups: tap toggles; groups listed in `mixer.criticalMuteGroups` engage only after a 1 s hold. Main LR is read-only unless `mixer.allowMain` is on; then a 1.5 s hold arms it for that phone (15 s idle, closing the sheet, a disconnect or the background disarms it), and mute or unmute asks first.
- **HostGuard.** Before a non-sim Host starts, it browses Bonjour for about 1.5 s and refuses to start if another non-sim Host is already advertising (TXT `role=host`, `sim=0`, different `id`). `--allow-second-host` overrides it. Sim Hosts never block and are never blocked.
- **Control-only Wi-Fi Host fallback.** If the Host Mac has no audio interface (for example a laptop on Wi-Fi), set `audio.mode: "off"`: listen-in is off, talkback is refused, and (when talkback is on) the talkback strip is still force-muted at boot, on reconnect and at shutdown.

The Mac window has one sidebar: Overview, Service, Slides, Audio, Switcher, Lights, Chat and Comms (talkback, presence, flight recorder). `-bbTab <name>` opens a tab at launch. Panels show a SIM tag for simulated devices and dim when their data is stale.

## Repo layout

```
Apps/BoothBuddy/          iOS app shell (Info.plist, assets, @main)
Apps/BoothBrain/          macOS app shell
Packages/BoothKit/        all logic
  BoothProtocol           shared wire models, JSON codec, binary audio frame format
  BoothSupport            shared logging, PCM16, OSC codec, monotonic clock
  BoothTransport          shared WebSocket client, Brain connection and Bonjour browser (Network.framework)
  BoothDesign             shared dark booth design tokens and SwiftUI components
  BoothMCP                read-only MCP endpoint and tools for AI apps
  BoothBrainCore          Brain: command router, server, X32, ProPresenter, PCO, ATEM, lighting, audio, talkback guard,
                          chat, flight recorder, and the Mac console (Host and Remote)
  BoothBuddyKit           iPhone: store, connection, audio and PTT, screens
  boothbrain / boothsmoke CLI Brain and end-to-end smoke client
Config/                   xcconfigs and an example Brain config
project.yml               XcodeGen spec; BoothBuddy.xcodeproj is generated from it and committed
```

`BoothBrainCore` and `BoothBuddyKit` never depend on each other; anything both need lives in a shared module. A future On PAR app adds `Apps/<App>` and, if needed, a new package under `Packages/`. Run `xcodegen generate` only when you add an app target; adding source files never changes the project.

## Safety model (talkback)

Talkback is opt-in. It is on only when `talkback.enabled` is true AND `talkback.strip` names a strip (Settings, Mixer tab). Unset keys mean on with `ch/32` for a simulated console and off for a real one. While talkback is off the Brain sends no boot, reconnect or shutdown mute, locks no strip (ch/32 is an ordinary channel on the phone and in the console policy), and refuses every press with `talkback_disabled`; the phone shows Hold to Talk as not set up. Everything below applies, unchanged, whenever talkback is on.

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
- **S11 No speaker leak:** listen-in plays on headphones / IEMs (wired or Bluetooth). With no headphones connected the Listen In pill turns amber ("iPhone Speaker") and plays on the speaker only after the operator confirms. If headphones disconnect while listening, listen-in stops and says so.
- **S12 Operator kill:** anyone with the `ptt.kill` permission (phones and consoles by default) can end someone else's talkback. It only ever closes, through the normal close path, and never needs a confirm.
- **S13 No default audio device:** with real Brain audio (`audio.mode: "device"`), talkback never plays through the Mac's default output and listen-in never taps the default input. An unset or missing device means talkback is refused (`audio_unavailable`).
- **S14 Restart and Apply:** every restart (including Apply from Settings) runs the boot order again, so the strip is force-muted before any client can connect. Apply is refused while someone is talking unless the operator confirms, which closes talkback first.

If the console cannot confirm a mute, every phone gets a critical alert: "TALKBACK MAY BE OPEN. Mute the talkback strip on the console". If Booth Brain crashes while talkback is open, the strip stays open (silent) until the Brain restarts.

## Safety model (commands)

Every command from phones, the Host window and Remote Consoles goes through one `CommandRouter`. No view or client calls a device directly.

- **C1 Permissions by role:** `producer` (phones; unknown roles too) gets `mixer.mics`, `pp.basic`, `pco`, `lighting`, `listen`, `ptt`, `ptt.kill`, `chat`, `flight`, `atem.preview`, `mixer.solo`, `mixer.names`, `mixer.dca` (DCA mute only) and `mixer.layout` (Live strips). `console` gets everything, adding `mixer.full`, `mixer.processing` (trim, low cut, EQ), `pp.jump`, `atem.cut`, `atem.macro`, `atem.stream`. Override per role with `permissions`. A refused command gets `ack.code: not_permitted`. The role is declared by the client after pairing, so this is a guard against mistakes, not authentication; the pairing code is the authentication.
- **C2 Confirm:** switcher program, cut, auto, macro, stream and record, Main LR mute or fader, and taking PCO Live from someone else need `confirmed: true`, else `confirm_required`.
- **C3 Freshness:** guarded commands carry `atMs` on the Brain clock. Older than 2 s (or more than 2 s ahead) is refused with `stale_command`. There is no offline command queue: commands while disconnected fail in the UI.
- **C4 Expect-state:** cut/auto/program carry the program and preview the operator saw, stream/record carry the state they saw, PCO advance carries the item id. A mismatch is refused with `stale_state`.
- **C5 Serial and dedupe:** one command at a time per device. A retry with the same id, or the same trigger from anyone within 300 ms, is acknowledged `deduped` and not run again.
- **C6 Console write policy:** outside the talkback gate, only on/mute and fader of channels, aux inputs, buses, DCAs, mute groups (and Main LR when armed) are writable. The talkback strip (any spelling), sends, LR/mono assigns, talkback config, scene/snippet recall, routing and headamps (analog gain) are never reachable (`locked_talkback` or a refusal). Three typed exceptions have their own checks and are read back: input channel names (`/ch/NN/config/name`, 1-12 printable ASCII, never the talkback strip, refused with `talkback_active` while talkback is open) and solo switches (`/-stat/solosw/NN` except the talkback strip's, and `/-stat/clear/solo`), and input processing for `mixer.processing` (`/ch/NN` and `/auxin/NN`: digital trim `preamp/trim`, low cut `preamp/hpon` + `preamp/hpf` (channels only), `eq/on` and 4-band `eq/B/type|f|g|q`; Brain builds every address, values are clamped to the X32 laws, drags are latest-wins every 50 ms and the release is read back). Solo is monitoring only: it never changes what the room hears. A DCA or mute group that the boot check reads as holding the talkback strip is refused (`locked_talkback`).
- **C7 Disarmed by default:** live switcher writes need `atem.controlArmed: true`; Main LR needs `mixer.allowMain: true` and a per-session arm (`mixer.armMain`, which ends after 15 s without a Main LR write and on disconnect). Otherwise `not_armed`. The simulators are always armed.
- **C8 Honest state:** lighting OSC and MIDI are "sent hh:mm:ss · unconfirmed", never confirmed. After lighting next/previous the Brain does not guess which cue is live. Red means on air only.

## Lighting and MIDI

- **Lightkey preset (default):** OSC to port 21600. A cue fires `/live/{page}/cue/{cue}/activate` from the cue's `page` (default `lighting.page`) and `cue` (default the cue name). A non-empty `address` always overrides. `nextAddress` and `previousAddress` are unset by default; the buttons appear only when they are set.
- **MIDI (optional, send-only, off by default):** set `lighting.midi.enabled` and one `destination`. A cue with `transport: "midi"` sends note-on, then note-off 100 ms later, on `midiChannel` (default `lighting.midi.channel`, 16) and `midiNote`. A cue uses exactly one transport.
- **ProPresenter keeps automation.** ProPresenter's own MIDI cues stay the only automatic trigger. The Brain never fires a cue by itself. List the channels and notes ProPresenter uses in `reservedChannels` / `reservedNotes`; a Brain cue there is refused (`midi_collision`) unless it sets `shareWithProPresenter: true`.
- **Scene import (Host, Devices > Lighting):** Import Lightkey (a .lightkeyproj project or .lkshow show file), Paste ("Page: Cue Name" or one cue per line) or CSV / JSON. A preview groups the scenes by page and lists rejected rows (for example names with "/" or OSC wildcard characters) before Replace or Add; Apply saves them. A .lightkeyproj is read from its Live pages (`livePanels`: each panel's name is the page, every cue in its cue lists, nested cue groups included). Reading .lkshow files is best effort and unverified against Lightkey's own format; Paste and CSV / JSON always work. Phones star favorites (`pinned`, saved on the Brain) and blackout-style cues ask before sending.
- **Monitor input (optional):** `monitorSource` is observe-only. It shows the last message seen, ignores the Brain's own echoes, and never forwards anything or fires a cue.

## Configuration

Config lives outside the repo at `~/Library/Application Support/BoothBrain/config.json`. It is written on first launch with every simulator on. See `Config/brain.config.example.json` for every key. All IPs in this repo are placeholders (`192.0.2.x`).

- `sim.*` or per-device `mode` (`sim`, `live`, `off`; `atem.mode` is `sim`, `native`, `off`): what each device runs as. A `mode` key wins over `sim.*`. With any real integration enabled, the Brain generates a random 6-digit pairing code, saves it in the config and shows it in its window and log.
- `mixer`: X32/M32 host and port 10023, the channels phones show (`ch`, `role`), `allowMain` (default `false`), `criticalMuteGroups` (default `[]`) and `liveStrips` (the phone's Live-tab strips, e.g. `["ch/1", "dca/2"]`; saved from the phone, unset = the configured channels).
- `talkback`: `enabled` and `strip` (e.g. `ch/32` or `auxin/07`; both opt-in, see the talkback safety model), `armed`, `maxSeconds`, `heartbeatTimeoutMs`, `targets` (`id`, `name`, `detail`, `buses`), `outputDeviceUID`, `outputChannel`.
- `listen`: `inputDeviceUID` and the mixes (`id`, `name`, 1-based `left`/`right` input channels).
- `propresenter`: host and port of the ProPresenter Network API. The Brain also fetches the live slide's image (`/v1/presentation/{uuid}/thumbnail/{index}`, once per slide change, JPEG up to 600 KB) and serves it to every client as `pp.thumbnail`; the phone's Live tab and the Mac Slides panel show it, with the slide text as the fallback. Not yet checked against a real ProPresenter.
- `pco`: `serviceTypeId` and optional `planId`. The Planning Center app id and secret go in Settings > PCO on the Host (stored in the Keychain) or the `PCO_APP_ID` / `PCO_SECRET` environment variables for the CLI.
- `atem`: host, `mode` (`native`, `sim`, `off`) and `controlArmed` (default `false`).
- `lighting`: OSC host and port (Lightkey default 21600), `preset` (`lightkey` or `raw`), `page`, cue list (`id`, `name`, `subtitle`, `address`, `args`, `page`, `cue`, `transport`, `midiChannel`, `midiNote`, `shareWithProPresenter`, `pinned`, `confirmBeforeFire`), `nextAddress`, `previousAddress` and `midi` (see above). Status is always "last sent", never confirmed.
- `audio.mode`: `device` (real interface, never the system default), `sim` or `off` (control-only Host).
- `permissions`: role to permission groups, e.g. `{"producer": ["pco", "chat", "ptt", "ptt.kill"]}`.
- `mcp`: `enabled` (default `false`), `port` (default 7414) and `token` (generated when MCP is turned on). See "Connect an AI app".
- `role` (`host` or `remote`), `hostId` and `simPortBase` (simulator ports, default 20000).

The Settings window (Cmd-,) on the Host edits these with one tab per device (mode, endpoint, Test, Discover) and applies them with one Apply. The Mixer tab also holds Talkback enabled and strip, `allowMain`, `criticalMuteGroups`, and "Phones get full mixer control" (adds `mixer.full` to the producer role). Planning Center credentials are stored only in the Keychain.

## Connect an AI app (MCP)

The Host can answer an AI app on the same Mac, such as Claude Code, over [MCP](https://modelcontextprotocol.io). It is off by default. In Settings > General > AI access (MCP) on the Host, turn on **Allow AI apps to read**, choose **Apply**, then copy the Claude Code command or the JSON into your AI app.

- Tools: `get_booth_status`, `list_channels`, `get_channel` (trim, low cut and EQ, read from the console), `get_service_plan` and `get_current_slide`. Report card scores come from Sound Buddy's own MCP server.
- **It can only read.** The tools have no path to `CommandRouter`, so they cannot send a command to any device. They use the Brain's own console connection and take no extra `/xremote` slot.
- It listens on `127.0.0.1:7414` only and needs the bearer token in the copied text. The token is stored in `config.json`, like the pairing code. **Make a new key** disconnects every AI app that has the old one.
- The AI app may send what it reads to its AI provider. Chat, team names, slide notes and stage messages are not offered.

## Sunday hardware checklist

1. Console is an X32 or M32 (Wing is not supported yet). `/xremote` serves at most four clients; count the existing iPad and editor apps.
2. Audio into the Brain Mac (USB card or Dante Virtual Soundcard). Patch the FOH, Broadcast and Band IEM mixes to card outputs and set `listen.mixes`.
3. Patch a card-return channel to a dedicated talkback strip. It must not be assigned to LR or mono, and its sends must go to in-ear buses only. Turn talkback on and set its strip in Settings (Mixer tab), then the target buses and the output device and channel. Without this, talkback stays off and no channel is touched.
4. Keep talkback disarmed until the routing is tested on site with nobody wearing in-ears. Then set `talkback.armed: true`.
5. ProPresenter: enable the Network API and set its host and port.
6. Planning Center: a Personal Access Token, the service type id, and PCO Live control permission for that user.
7. ATEM: give it a fixed IP. Leave `atem.controlArmed: false` until preview, cut, macro and stream commands have been tried on the real switcher outside a service. The protocol is firmware-sensitive.
8. Lighting: confirm Lightkey's OSC port and the `/live/{page}/cue/{cue}/activate` address for a cue whose name has spaces, then set `nextAddress` / `previousAddress` only if Lightkey has them. For MIDI, pick the destination and write ProPresenter's channels and notes into `reservedChannels` / `reservedNotes`.
9. Bonjour discovery: run `dns-sd -B _blackmagic._tcp` and `dns-sd -B _osc._udp` to confirm the ATEM and Lightkey service types; `dns-sd -B _boothbuddy._tcp` shows the Host with its TXT `role`, `id` and `sim`.
10. One Host only: quit any other Booth Brain Host. Extra Macs launch with `-bbRole remote`.
11. Main LR stays disarmed (`mixer.allowMain: false`) unless the audio lead asks for it.
12. On the Brain Mac: allow Local Network, Microphone and firewall prompts, and prevent sleep (the Brain also holds a no-idle-sleep assertion). Ad-hoc signing may re-prompt after rebuilds.
13. A free Apple ID build on the iPhone expires after 7 days.

## Not yet verified on hardware

Built and tested against the simulators only; confirm on site before relying on it:

- **X32/M32:** the `/meters/2` bus/main block layout, DCA (`/dca/N/...`) and mute group (`/config/mute/N`) addresses, `grp/dca` / `grp/mute` bitmasks (boot warning), the `/xinfo` reply layout, and whether a console at the four-client `/xremote` limit stops sending meters.
- **ProPresenter 7:** `/v1/presentation/active/{index}/trigger`, `/v1/timers`, `/v1/timers/current`, `/v1/timer/{id}/{op}`, the slide fields of `/v1/presentation/active`, and `GET /version`.
- **Planning Center:** `/services/v2/me`, Live `toggle_control` / `go_to_next_item` / `go_to_previous_item`, the controller relationship, and `/services/v2/service_types`.
- **ATEM:** the reliable-send layer (packet ids, ACKs, retransmit, in-order receive), the write commands (preview, program, cut, auto, macro run, stream, record) and the macro, transition, stream and record state parsers, all ported from atem-connection.
- **Lighting:** Lightkey's address format and name escaping; CoreMIDI destination lookup, note timing and the monitor input.
- **Discovery and remote:** the `_blackmagic._tcp` and `_osc._udp` service types, HostGuard timing on a real LAN, and Remote Console connections across machines.

## Contributing

Contributions are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT. See [LICENSE](LICENSE). Third-party code is listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
