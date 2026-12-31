# Contributing to Booth Buddy

Thanks for wanting to help. UI, bug fixes, docs and gear integrations are all welcome.

## How it works

1. **Open an issue first** for anything bigger than a small fix, so we can agree on the approach before you put time in.
2. **Fork** the repo and create a branch off `main`.
3. Make your change, then open a **pull request** against `main`.
4. The maintainer (@patrob) reviews every PR. `main` is protected: nothing merges without that approval.

## Getting set up

No church hardware needed. Follow the [Quick start](README.md#quick-start-no-church-hardware-needed) in the README: open `BoothBuddy.xcodeproj`, run the **BoothBrain** scheme on your Mac (it starts with every simulator on), then run **BoothBuddy** on your iPhone or the simulator.

## Before you open a PR

- Build both schemes (BoothBrain and BoothBuddy) in Xcode.
- Run the design check: `scripts/check-design.sh` (shared colours unedited, none hard-coded in screens)
- Run the smoke test: `scripts/smoke.sh`
- Keep the PR focused on one thing. Smaller PRs get reviewed faster.
- **UI changes:** include before/after screenshots (Mac window and/or iPhone) in the PR description.
- Never commit credentials, API keys, signing settings or your `Config/Local.xcconfig`.

## Code layout

- `Packages/BoothKit` — shared code; most logic lives here.
- `Apps/BoothBrain` — the macOS app (thin shell).
- `Apps/BoothBuddy` — the iPhone app (thin shell).

Follow the style of the code around you: SwiftUI, Swift concurrency, no new third-party dependencies without discussing it in an issue first.

## Licensing of contributions

Booth Buddy is MIT licensed. By submitting a pull request you agree that your contribution is licensed under the same [MIT License](LICENSE), and that you have the right to submit it.

## Reporting security issues

Please don't open a public issue for security problems. See [SECURITY.md](SECURITY.md).
