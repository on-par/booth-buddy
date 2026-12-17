# Booth Buddy

A church production command center, all native Swift.

- **Booth Brain**: a macOS server that sits in the booth and talks to the gear on the local network: Behringer X32 / Midas M32 (OSC), ProPresenter (Network API), Blackmagic ATEM (control and state), and Planning Center Online Services.
- **Booth Buddy**: a SwiftUI iPhone app that connects to Booth Brain for service flow, audio, talkback, and booth chat.

Shared code lives in the `BoothKit` Swift package; the apps are thin shells on top of it.

No credentials live in this repo. Planning Center and other service credentials are entered at runtime on the Mac running Booth Brain.
