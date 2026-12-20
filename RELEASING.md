# Releasing

`scripts/release.sh` builds and ships both apps from the release Mac. It can run in a T3 Code thread. It holds no secrets and never prints credential values. All output goes to `build/release/` (gitignored).

**Get Patrick's OK before you publish anything** (`mac --publish` or `ios`). The dry runs below send nothing to Apple or GitHub.

## Prerequisites (on the release Mac)

- Xcode with the iOS platform. No Xcode account sign-in is needed: the script uses the API key.
- In the login keychain: a **Developer ID Application** identity (Mac DMG) and an **Apple Distribution** identity (iPhone).
- The **Booth Buddy App Store** provisioning profile installed (Xcode > Settings > Accounts > Download Manual Profiles). Set `BOOTH_IOS_PROFILE` to use a different profile name.
- An App Store Connect API key. The script looks for it in this order:
  1. `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_PATH` in the environment.
  2. `~/.appstoreconnect/ship-it.env` (mode 600, plain `KEY=value` lines; `BOOTH_ASC_ENV_FILE` overrides the path).
  3. `launchctl getenv ASC_ISSUER_ID` (issuer only).

  If `ASC_KEY_PATH` is not set, `~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8` is used.
- `gh` signed in (only for `mac --publish`).
- The team id comes from the Developer ID identity. Set `BOOTH_TEAM_ID` to override it.

## 1. Preflight

```sh
scripts/release.sh doctor
```

Every line must be `OK`. It changes nothing. It names the source of the credentials (for example `ship-it.env`), never their values.

## 2. Mac DMG (Booth Brain)

1. Bump `CFBundleShortVersionString` (and `CFBundleVersion`) in `Apps/BoothBrain/Info.plist` on a branch, merge it to `main`, then check out the merged `main` with a clean tree.
2. Optional check, nothing goes to Apple: `scripts/release.sh mac --dry-run`. It builds the universal Release app, signs it with Developer ID and the hardened runtime, and verifies the signature, the `arm64 x86_64` slices and the audio-input entitlement.
3. Build, notarize and verify the DMG: `scripts/release.sh mac`. Output: `build/release/BoothBrain-<version>.dmg` and `.dmg.sha256`.
4. With Patrick's OK, publish: `scripts/release.sh mac --publish [--notes-file notes.md]`. This creates tag `v<version>` on HEAD, pushes only that tag, and creates a GitHub prerelease with both files. It never pushes a branch.

`mac` refuses to run if the tree is dirty or tag `v<version>` already exists. `--publish` also refuses if HEAD is not on `origin/main`.

## 3. iPhone TestFlight (Booth Buddy)

1. Bump `CFBundleVersion` (the build number must be new) and, if needed, `CFBundleShortVersionString` in `Apps/BoothBuddy/Info.plist`. Merge to `main` and check it out clean. The script never bumps versions.
2. Optional check, nothing is uploaded: `scripts/release.sh ios --archive-only`. It archives and exports a local `.ipa` to `build/release/ios-<version>-<build>/export/`.
3. With Patrick's OK, upload: `scripts/release.sh ios`. It archives and uploads to App Store Connect.

## 4. Verify

- Mac, already checked by the script; to check again:
  ```sh
  spctl -a -t open --context context:primary-signature -vv build/release/BoothBrain-<version>.dmg   # "accepted"
  xcrun stapler validate build/release/BoothBrain-<version>.dmg                                   # "worked"
  shasum -a 256 -c build/release/BoothBrain-<version>.dmg.sha256                                  # run in build/release
  ```
- GitHub: the release `v<version>` is marked Pre-release and has exactly two assets, `BoothBrain-<version>.dmg` and `BoothBrain-<version>.dmg.sha256`. The in-app updater reads the releases list and checks the `.sha256`.
- TestFlight: the build appears in App Store Connect > Booth Buddy > TestFlight after processing (usually 5 to 30 minutes).

## Known limits

- **`gh release` may be denied** in Claude Code (deny rules block `gh release *` and `curl *`). Do not work around it. If the GitHub step fails, the script prints the DMG path and the exact `gh release create` command, and exits nonzero. The tag is already pushed. Someone whose `gh` is not restricted runs that command from this repo.
- **No registered devices** on the team means Xcode cannot make a development profile, so the iPhone build signs manually with the App Store profile. If that profile expires, download it again (see Prerequisites).
- Notarization needs network access to Apple and usually takes 1 to 5 minutes per submission (the app zip, then the DMG).
- xcodebuild writes the `-authenticationKey*` arguments into its own logs (`build/release/ios-*` and `.xcdistributionlogs` in `$TMPDIR`). The script replaces those values with their names when it exits. Never add `set -x` to the script and never paste credential values into a thread or a tracked file.
