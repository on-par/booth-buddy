#!/bin/zsh
# Booth Buddy release script. See RELEASING.md.
#
#   scripts/release.sh doctor                                   preflight, changes nothing
#   scripts/release.sh mac [--dry-run] [--publish] [--notes-file FILE]
#   scripts/release.sh ios [--archive-only]
#
# Secrets: this script never prints, logs or writes App Store Connect credential values. They are
# passed only as arguments to Apple tools. Do not add `set -x` to this file.
set -u
setopt pipefail 2>/dev/null
unsetopt xtrace 2>/dev/null

SELF="${0:A}"
ROOT="${SELF:h:h}"
START_DIR="$PWD"
cd "$ROOT" || exit 1

PROJECT=BoothBuddy.xcodeproj
OUT="$ROOT/build/release"
ASC_ENV_FILE="${BOOTH_ASC_ENV_FILE:-$HOME/.appstoreconnect/ship-it.env}"
ASC_SOURCE=""

say()  { print -r -- "release: $*"; }
ok()   { print -r -- "  OK       $*"; }
miss() { print -r -- "  MISSING  $*"; }
warn() { print -r -- "  WARN     $*"; }
die()  { print -r -- "release: ERROR: $*" >&2; exit 1; }

usage() {
  sed -n '2,7p' "$SELF" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

plist_get() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null; }

# ---------- credentials ----------

# Reads ASC_KEY_ID / ASC_ISSUER_ID / ASC_KEY_PATH from a KEY=value file without executing it.
# Only fills variables that are still empty, so the environment always wins.
load_asc_env_file() {
  local file="$1" line key val loaded=0
  [[ -r "$file" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    line="${line#export }"
    key="${line%%=*}"
    [[ "$key" == "$line" ]] && continue
    val="${line#*=}"
    val="${val%"${val##*[![:space:]]}"}"
    if [[ "$val" == \"*\" || "$val" == \'*\' ]]; then val="${val:1:-1}"; fi
    case "$key" in
      ASC_KEY_ID|ASC_ISSUER_ID|ASC_KEY_PATH)
        [[ -n "${(P)key:-}" ]] && continue
        [[ "$key" == ASC_KEY_PATH ]] && val="${val/#\~/$HOME}" && val="${val/#\$HOME/$HOME}"
        typeset -g "$key=$val"
        loaded=1
        ;;
    esac
  done < "$file"
  return $(( loaded ? 0 : 1 ))
}

# Resolves credentials into ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH. Returns 1 and names the
# missing variable(s) if anything is unresolved. Never prints values.
resolve_asc() {
  typeset -g ASC_KEY_ID="${ASC_KEY_ID:-}" ASC_ISSUER_ID="${ASC_ISSUER_ID:-}" ASC_KEY_PATH="${ASC_KEY_PATH:-}"
  local -a sources
  [[ -n "$ASC_KEY_ID$ASC_ISSUER_ID$ASC_KEY_PATH" ]] && sources+=(environment)
  if [[ -z "$ASC_KEY_ID" || -z "$ASC_ISSUER_ID" || -z "$ASC_KEY_PATH" ]]; then
    load_asc_env_file "$ASC_ENV_FILE" && sources+=("${ASC_ENV_FILE:t}")
  fi
  if [[ -z "$ASC_ISSUER_ID" ]]; then
    ASC_ISSUER_ID="$(launchctl getenv ASC_ISSUER_ID 2>/dev/null)"
    [[ -n "$ASC_ISSUER_ID" ]] && sources+=(launchctl)
  fi
  if [[ -z "$ASC_KEY_PATH" && -n "$ASC_KEY_ID" ]]; then
    local guess="$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8"
    [[ -r "$guess" ]] && ASC_KEY_PATH="$guess"
  fi
  ASC_SOURCE="${(j:, :)sources}"
  local -a missing
  [[ -z "$ASC_KEY_ID" ]] && missing+=(ASC_KEY_ID)
  [[ -z "$ASC_ISSUER_ID" ]] && missing+=(ASC_ISSUER_ID)
  if [[ -z "$ASC_KEY_PATH" ]]; then missing+=(ASC_KEY_PATH)
  elif [[ ! -r "$ASC_KEY_PATH" ]]; then missing+=("ASC_KEY_PATH (file not readable)")
  fi
  if (( ${#missing} )); then
    ASC_MISSING="${(j:, :)missing}"
    return 1
  fi
  return 0
}

require_asc() {
  resolve_asc || die "App Store Connect credentials unresolved: $ASC_MISSING. Set them in the environment or in ${ASC_ENV_FILE/#$HOME/~}."
  set_auth_args
  say "App Store Connect credentials from: ${ASC_SOURCE:-unknown}"
}

typeset -ga NOTARY_AUTH XCODE_AUTH REDACT_PATHS
set_auth_args() {
  NOTARY_AUTH=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
  XCODE_AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$ASC_KEY_PATH"
              -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
}

# Replaces credential values with their NAMES, so tool output shown or kept in logs never holds them.
redact() {
  local s; s="$(cat)"
  [[ -n "${ASC_ISSUER_ID:-}" ]] && s="${s//$ASC_ISSUER_ID/<ASC_ISSUER_ID>}"
  [[ -n "${ASC_KEY_ID:-}" ]] && s="${s//$ASC_KEY_ID/<ASC_KEY_ID>}"
  print -r -- "$s"
}
redact_file() {  # rewrites $1 only if it contains a credential value
  [[ -f "$1" ]] || return 0
  local -a needles
  [[ -n "${ASC_ISSUER_ID:-}" ]] && needles+=(-e "$ASC_ISSUER_ID")
  [[ -n "${ASC_KEY_ID:-}" ]] && needles+=(-e "$ASC_KEY_ID")
  (( ${#needles} )) && grep -qF "${needles[@]}" -- "$1" 2>/dev/null || return 0
  local tmp="$1.redact"
  redact < "$1" > "$tmp" && mv -f "$tmp" "$1"
}
# Redacts every file under each path in REDACT_PATHS, plus the .xcdistributionlogs folders xcodebuild
# names in them (written to $TMPDIR, and they hold the -authenticationKey* arguments).
redact_logs() {
  local p f d
  for p in "${REDACT_PATHS[@]}"; do
    [[ -f "$p" ]] && for d in ${(f)"$(grep -oE '/[^ "]*\.xcdistributionlogs' "$p" 2>/dev/null | sort -u)"}; do
      [[ -d "$d" ]] && REDACT_PATHS+=("$d")
    done
  done
  for p in "${REDACT_PATHS[@]}"; do
    if [[ -d "$p" ]]; then for f in "$p"/**/*(N.); do redact_file "$f"; done
    else redact_file "$p"; fi
  done
}
trap 'redact_logs' EXIT
trap 'redact_logs; exit 130' INT TERM

# ---------- signing identities / team ----------

identity_named() {  # prints the first valid codesigning identity whose name starts with $1
  security find-identity -v -p codesigning 2>/dev/null \
    | sed -nE "s/^ *[0-9]+\) [0-9A-F]{40} \"($1[^\"]*)\"\$/\1/p" | head -1
}

resolve_team() {
  if [[ -n "${BOOTH_TEAM_ID:-}" ]]; then TEAM_ID="$BOOTH_TEAM_ID"; return 0; fi
  local id; id="$(identity_named 'Developer ID Application: ')"
  [[ -z "$id" ]] && id="$(identity_named 'Apple Distribution: ')"
  TEAM_ID="$(print -r -- "$id" | sed -nE 's/.*\(([A-Z0-9]{10})\)$/\1/p')"
  [[ -n "$TEAM_ID" ]]
}

IOS_BUNDLE_ID="com.onpar.boothbuddy"
IOS_PROFILE="${BOOTH_IOS_PROFILE:-Booth Buddy App Store}"

# Prints "ok" if an unexpired App Store provisioning profile named $IOS_PROFILE for $IOS_BUNDLE_ID
# is installed. Archive and export sign manually with it, so no registered device is needed.
ios_profile_status() {
  local dir f xml name appid exp
  for dir in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles"; do
    for f in "$dir"/*.mobileprovision(N); do
      xml="$(security cms -D -i "$f" 2>/dev/null)" || continue
      name="$(print -r -- "$xml" | plutil -extract Name raw -o - - 2>/dev/null)"
      appid="$(print -r -- "$xml" | plutil -extract Entitlements.application-identifier raw -o - - 2>/dev/null)"
      [[ "$name" == "$IOS_PROFILE" && "$appid" == *".$IOS_BUNDLE_ID" ]] || continue
      exp="$(print -r -- "$xml" | plutil -extract ExpirationDate raw -o - - 2>/dev/null)"
      if [[ -n "$exp" ]] && (( $(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$exp" +%s 2>/dev/null || print 0) > $(date +%s) )); then
        print ok; return 0
      fi
    done
  done
  return 1
}

# ---------- git guards ----------

require_clean_tree() {
  if [[ -n "$(git status --porcelain)" ]]; then
    if (( ${1:-0} )); then warn "working tree is dirty (allowed for this dry run)"; return 0; fi
    git status --short
    die "working tree is dirty. Commit or stash first."
  fi
}

tag_exists() {  # 0 = exists locally or on origin, 1 = free, 2 = origin unreachable
  git rev-parse -q --verify "refs/tags/$1" >/dev/null && return 0
  local remote; remote="$(git ls-remote --tags origin "refs/tags/$1" 2>/dev/null)" || return 2
  [[ -n "$remote" ]]
}

# ---------- doctor ----------

cmd_doctor() {
  local bad=0
  say "doctor (changes nothing)"

  if xcrun --find xcodebuild >/dev/null 2>&1; then ok "Xcode: $(xcodebuild -version 2>/dev/null | head -1)"; else miss "Xcode command line tools"; bad=1; fi
  local t
  for t in notarytool stapler; do
    if xcrun --find "$t" >/dev/null 2>&1; then ok "xcrun $t"; else miss "xcrun $t"; bad=1; fi
  done
  for t in codesign hdiutil spctl lipo ditto shasum; do
    if command -v "$t" >/dev/null 2>&1; then ok "$t"; else miss "$t"; bad=1; fi
  done

  local devid dist
  devid="$(identity_named 'Developer ID Application: ')"
  dist="$(identity_named 'Apple Distribution: ')"
  if [[ -n "$devid" ]]; then ok "identity: $devid"; else miss "Developer ID Application identity (needed for mac)"; bad=1; fi
  if [[ -n "$dist" ]]; then ok "identity: $dist"; else miss "Apple Distribution identity (needed for ios)"; bad=1; fi
  if resolve_team; then ok "team id resolved${BOOTH_TEAM_ID:+ (BOOTH_TEAM_ID)}"; else miss "team id (set BOOTH_TEAM_ID)"; bad=1; fi

  if resolve_asc; then
    ok "ASC credentials from: $ASC_SOURCE"
    local json n last
    set_auth_args
    if json="$(xcrun notarytool history "${NOTARY_AUTH[@]}" --output-format json 2>/dev/null)"; then
      n="$(print -r -- "$json" | plutil -extract history raw -o - - 2>/dev/null)"
      last="$(print -r -- "$json" | plutil -extract history.0.status raw -o - - 2>/dev/null)"
      ok "notarytool auth works (${n:-0} submissions, last: ${last:-none})"
    else
      miss "notarytool auth failed (check the API key role and that ASC_ISSUER_ID matches the key)"; bad=1
    fi
  else
    miss "ASC credentials: $ASC_MISSING (environment or ${ASC_ENV_FILE/#$HOME/~})"; bad=1
  fi

  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then ok "gh auth status"; else miss "gh auth status (run gh auth login; needed for mac --publish)"; bad=1; fi

  local mac_version ios_version ios_build
  mac_version="$(plist_get Apps/BoothBrain/Info.plist CFBundleShortVersionString)"
  ios_version="$(plist_get Apps/BoothBuddy/Info.plist CFBundleShortVersionString)"
  ios_build="$(plist_get Apps/BoothBuddy/Info.plist CFBundleVersion)"
  tag_exists "v$mac_version"
  case $? in
    0) warn "Booth Brain version $mac_version: tag v$mac_version already exists (bump the version before a mac release)" ;;
    1) ok "Booth Brain version $mac_version (tag v$mac_version is free)" ;;
    *) warn "Booth Brain version $mac_version: cannot reach origin to check tag v$mac_version" ;;
  esac
  ok "Booth Buddy version $ios_version build $ios_build"
  [[ -n "$(git status --porcelain)" ]] && warn "working tree is dirty (mac and ios refuse to run)"

  if [[ "$(ios_profile_status)" == ok ]]; then ok "provisioning profile \"$IOS_PROFILE\" ($IOS_BUNDLE_ID)"
  else miss "provisioning profile \"$IOS_PROFILE\" for $IOS_BUNDLE_ID (needed for ios; set BOOTH_IOS_PROFILE or download it in Xcode)"; bad=1; fi

  if (( bad )); then say "doctor: something required is missing"; return 1; fi
  say "doctor: ready"
}

# ---------- notarize helper ----------

notarize() {  # $1 = file to submit
  # Note: never name a local "status" in zsh; it is a read-only special parameter.
  local file="$1" json err="$1.notary.err" result id
  say "notarizing ${file:t} (this waits for Apple)"
  json="$(xcrun notarytool submit "$file" "${NOTARY_AUTH[@]}" --wait --output-format json 2>"$err")"
  REDACT_PATHS+=("$err"); redact_file "$err"
  result="$(print -r -- "$json" | plutil -extract status raw -o - - 2>/dev/null)"
  id="$(print -r -- "$json" | plutil -extract id raw -o - - 2>/dev/null)"
  if [[ "$result" != Accepted ]]; then
    { print -r -- "$json"; cat "$err"; } | redact >&2
    if [[ -n "$id" ]]; then
      say "notary log:"
      xcrun notarytool log "$id" "${NOTARY_AUTH[@]}" 2>&1 | redact | head -60 >&2
    fi
    die "notarization of ${file:t} was not accepted (status: ${result:-unknown})"
  fi
  say "notarization accepted (${file:t})"
}

# ---------- mac ----------

cmd_mac() {
  local dry=0 publish=0 notes=""
  while (( $# )); do
    case "$1" in
      --dry-run) dry=1 ;;
      --publish) publish=1 ;;
      --notes-file) shift; notes="${1:-}"; [[ -n "$notes" && "$notes" != /* ]] && notes="$START_DIR/$notes"
                    [[ -r "$notes" ]] || die "--notes-file: cannot read '${1:-}'" ;;
      -h|--help) usage ;;
      *) die "mac: unknown option $1" ;;
    esac
    shift
  done
  (( dry && publish )) && die "--dry-run and --publish cannot be combined"

  local version tag
  version="$(plist_get Apps/BoothBrain/Info.plist CFBundleShortVersionString)"
  [[ -n "$version" ]] || die "cannot read CFBundleShortVersionString from Apps/BoothBrain/Info.plist"
  tag="v$version"
  say "Booth Brain $version$( (( dry )) && print -r -- ' (dry run: build + sign + verify only, no notarization)')"

  require_clean_tree "$dry"
  tag_exists "$tag"
  case $? in
    0) if (( dry )); then warn "tag $tag already exists"
       else die "tag $tag already exists. Bump CFBundleShortVersionString in Apps/BoothBrain/Info.plist."; fi ;;
    2) if (( dry )); then warn "cannot reach origin to check tag $tag"
       else die "cannot reach origin to check whether tag $tag exists"; fi ;;
  esac
  if (( publish )); then
    git fetch --quiet origin main || die "git fetch origin main failed"
    git merge-base --is-ancestor HEAD origin/main \
      || [[ "${BOOTH_ALLOW_UNMERGED:-0}" == 1 ]] \
      || die "HEAD is not on origin/main. Release from merged main (or set BOOTH_ALLOW_UNMERGED=1)."
  fi

  resolve_team || die "cannot resolve the team id. Set BOOTH_TEAM_ID."
  local identity; identity="$(identity_named "Developer ID Application: ")"
  [[ -n "$identity" ]] || die "no Developer ID Application identity in the keychain"
  (( dry )) || require_asc

  local run="$OUT/mac-$version" dd ent app zip dmg stage
  rm -rf "$run"; mkdir -p "$run" || die "cannot create $run"
  dd="$run/DerivedData"; ent="$run/BoothBrain.entitlements"
  /usr/libexec/PlistBuddy -c "Add :com.apple.security.device.audio-input bool true" "$ent" >/dev/null || die "cannot write entitlements"

  say "building universal Release app (log: ${run#$ROOT/}/build.log)"
  xcodebuild build -project "$PROJECT" -scheme BoothBrain -configuration Release \
    -destination 'platform=macOS' -derivedDataPath "$dd" \
    DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" \
    ENABLE_HARDENED_RUNTIME=YES CODE_SIGN_ENTITLEMENTS="$ent" OTHER_CODE_SIGN_FLAGS=--timestamp \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
    > "$run/build.log" 2>&1 \
    || { grep -E 'error:' "$run/build.log" | head -20 >&2; die "xcodebuild failed (see ${run#$ROOT/}/build.log)"; }

  app="$dd/Build/Products/Release/BoothBrain.app"
  [[ -d "$app" ]] || die "built app not found at $app"
  local built; built="$(plist_get "$app/Contents/Info.plist" CFBundleShortVersionString)"
  [[ "$built" == "$version" ]] || die "built app reports version '$built', expected '$version'"

  codesign --verify --deep --strict "$app" || die "codesign verify failed"
  ok "codesign --verify --deep --strict"
  local archs; archs="$(lipo -archs "$app/Contents/MacOS/BoothBrain")"
  [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]] || die "binary is not universal (archs: $archs)"
  ok "universal binary ($archs)"
  local sig ents; sig="$(codesign -dvv "$app" 2>&1)"; ents="$(codesign -d --entitlements - --xml "$app" 2>/dev/null)"
  [[ "$sig" == *flags=*runtime* ]] || die "hardened runtime flag missing"
  ok "hardened runtime"
  [[ "$ents" == *com.apple.security.device.audio-input* ]] || die "audio-input entitlement missing"
  ok "audio-input entitlement"
  [[ "$sig" == *$'\n'"Authority=Developer ID Application: "* ]] || die "app is not signed with Developer ID"
  ok "signed with Developer ID"

  if (( dry )); then
    say "dry run done. Signed app: ${app#$ROOT/}. Nothing was sent to Apple."
    return 0
  fi

  zip="$run/BoothBrain-$version.zip"
  ditto -c -k --keepParent "$app" "$zip" || die "zip failed"
  notarize "$zip"
  xcrun stapler staple "$app" >/dev/null || die "stapling the app failed"
  ok "app stapled"

  stage="$run/dmg-root"; dmg="$OUT/BoothBrain-$version.dmg"
  mkdir -p "$stage" && ditto "$app" "$stage/BoothBrain.app" && ln -s /Applications "$stage/Applications" || die "cannot stage DMG"
  rm -f "$dmg" "$dmg.sha256"
  hdiutil create -volname "Booth Brain" -srcfolder "$stage" -ov -format UDZO "$dmg" >/dev/null || die "hdiutil create failed"
  codesign --sign "$identity" --timestamp "$dmg" || die "signing the DMG failed"
  notarize "$dmg"
  xcrun stapler staple "$dmg" >/dev/null || die "stapling the DMG failed"
  xcrun stapler validate "$dmg" >/dev/null || die "stapler validate failed"
  ok "stapler validate"
  local gk; gk="$(spctl -a -t open --context context:primary-signature -vv "$dmg" 2>&1)"
  [[ "$gk" == *": accepted"* ]] || { print -r -- "$gk" >&2; die "Gatekeeper (spctl) rejected the DMG"; }
  ok "spctl accepted"
  (cd "$OUT" && shasum -a 256 "${dmg:t}" > "${dmg:t}.sha256") || die "sha256 failed"
  ok "sha256: $(cut -d' ' -f1 "$dmg.sha256")"
  say "DMG ready: ${dmg#$ROOT/}"
  say "      and: ${dmg#$ROOT/}.sha256"

  (( publish )) || { say "not published (run again with --publish after Patrick's OK)"; return 0; }

  say "tagging $tag at $(git rev-parse --short HEAD) and pushing only that tag"
  git tag "$tag" HEAD || die "git tag failed"
  git push origin "refs/tags/$tag" || die "pushing tag $tag failed (the local tag exists; delete it with 'git tag -d $tag' to retry)"

  local -a notes_args
  if [[ -n "$notes" ]]; then notes_args=(--notes-file "$notes"); else notes_args=(--generate-notes); fi
  if gh release create "$tag" --verify-tag --prerelease --title "Booth Brain $version" "${notes_args[@]}" \
       "$dmg" "$dmg.sha256"; then
    say "published GitHub prerelease $tag"
    return 0
  fi
  print -r -- ""
  print -r -- "release: The GitHub release was NOT created (gh release is denied here or failed)."
  print -r -- "release: Tag $tag is pushed. The DMG is ready at:"
  print -r -- "    $dmg"
  print -r -- "    $dmg.sha256"
  print -r -- "release: Someone whose gh is not restricted must run, from this repo:"
  local notes_hint="--generate-notes"; [[ -n "$notes" ]] && notes_hint="--notes-file ${(q-)notes}"
  print -r -- "    gh release create $tag --verify-tag --prerelease --title \"Booth Brain $version\" $notes_hint \\"
  print -r -- "      build/release/${dmg:t} build/release/${dmg:t}.sha256"
  exit 1
}

# ---------- ios ----------

cmd_ios() {
  local archive_only=0
  while (( $# )); do
    case "$1" in
      --archive-only) archive_only=1 ;;
      -h|--help) usage ;;
      *) die "ios: unknown option $1" ;;
    esac
    shift
  done

  local version build
  version="$(plist_get Apps/BoothBuddy/Info.plist CFBundleShortVersionString)"
  build="$(plist_get Apps/BoothBuddy/Info.plist CFBundleVersion)"
  [[ -n "$version" && -n "$build" ]] || die "cannot read the version from Apps/BoothBuddy/Info.plist"
  say "Booth Buddy $version ($build)$( (( archive_only )) && print -r -- ' (archive-only: local .ipa, no upload)')"

  require_clean_tree "$archive_only"
  resolve_team || die "cannot resolve the team id. Set BOOTH_TEAM_ID."
  require_asc

  [[ "$(ios_profile_status)" == ok ]] || die "provisioning profile \"$IOS_PROFILE\" for $IOS_BUNDLE_ID is not installed or expired (see RELEASING.md)"
  local dist; dist="$(identity_named 'Apple Distribution: ')"
  [[ -n "$dist" ]] || die "no Apple Distribution identity in the keychain"

  local run="$OUT/ios-$version-$build" archive opts export_dir
  rm -rf "$run"; mkdir -p "$run" || die "cannot create $run"
  archive="$run/BoothBuddy.xcarchive"; opts="$run/ExportOptions.plist"; export_dir="$run/export"
  REDACT_PATHS+=("$run/archive.log" "$run/export.log" "$export_dir")

  say "archiving (log: ${run#$ROOT/}/archive.log)"
  xcodebuild archive -project "$PROJECT" -scheme BoothBuddy -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$archive" -derivedDataPath "$run/DerivedData" \
    DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Distribution" \
    PROVISIONING_PROFILE_SPECIFIER="$IOS_PROFILE" "${XCODE_AUTH[@]}" > "$run/archive.log" 2>&1
  local rc=$?; redact_logs
  (( rc == 0 )) || { grep -E 'error:' "$run/archive.log" | head -20 >&2; die "xcodebuild archive failed (see ${run#$ROOT/}/archive.log)"; }
  local archived_version archived_build
  archived_version="$(plist_get "$archive/Info.plist" ApplicationProperties:CFBundleShortVersionString)"
  archived_build="$(plist_get "$archive/Info.plist" ApplicationProperties:CFBundleVersion)"
  [[ "$archived_version" == "$version" && "$archived_build" == "$build" ]] \
    || die "archive reports $archived_version ($archived_build), expected $version ($build)"
  ok "archive $archived_version ($archived_build)"

  local dest=upload; (( archive_only )) && dest=export
  /usr/libexec/PlistBuddy -c "Add :method string app-store-connect" -c "Add :destination string $dest" \
      -c "Add :teamID string $TEAM_ID" -c "Add :signingStyle string manual" \
      -c "Add :signingCertificate string Apple Distribution" \
      -c "Add :provisioningProfiles dict" -c "Add :provisioningProfiles:$IOS_BUNDLE_ID string $IOS_PROFILE" \
      -c "Add :manageAppVersionAndBuildNumber bool false" -c "Add :uploadSymbols bool true" \
      "$opts" >/dev/null || die "cannot write ExportOptions.plist"

  say "exporting ($dest; log: ${run#$ROOT/}/export.log)"
  xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$opts" -exportPath "$export_dir" \
    "${XCODE_AUTH[@]}" > "$run/export.log" 2>&1
  rc=$?; redact_logs
  (( rc == 0 )) || { grep -E 'error:' "$run/export.log" | head -20 >&2; die "export failed (see ${run#$ROOT/}/export.log)"; }

  if (( archive_only )); then
    local ipa; ipa="$(print -r -- "$export_dir"/*.ipa(N[1]))"
    [[ -n "$ipa" ]] || die "export finished but no .ipa found in ${export_dir#$ROOT/}"
    ok "ipa: ${ipa#$ROOT/}"
    say "archive-only done. Nothing was uploaded."
    return 0
  fi
  say "uploaded Booth Buddy $version ($build) to App Store Connect."
  say "It appears in TestFlight after Apple finishes processing (usually 5-30 minutes)."
}

# ---------- main ----------

case "${1:-}" in
  doctor) shift; cmd_doctor "$@" ;;
  mac)    shift; cmd_mac "$@" ;;
  ios)    shift; cmd_ios "$@" ;;
  -h|--help|help|"") usage 0 ;;
  *) print -r -- "release: unknown command '$1'" >&2; usage 1 ;;
esac
