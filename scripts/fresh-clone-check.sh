#!/bin/zsh
# Clones the CURRENT local commit (HEAD of this checkout, not origin) into a temp dir and runs the three
# xcodebuild builds there with no generation step. Deletes the temp clone afterwards.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHA="$(git -C "$ROOT" rev-parse HEAD)"
TMP="$(mktemp -d -t boothbuddy-fresh)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

echo "fresh-clone-check: cloning ${SHA:0:12} into a temp dir"
git clone --quiet --no-checkout "$ROOT" "$TMP/repo" || { echo "FAIL clone"; exit 1; }
git -C "$TMP/repo" checkout --quiet --detach "$SHA" || { echo "FAIL checkout"; exit 1; }
cd "$TMP/repo"

fail=0
run() {
  local name="$1"; shift
  if xcodebuild "$@" -derivedDataPath "$TMP/dd" -quiet > "$TMP/$name.log" 2>&1; then
    echo "PASS $name"
  else
    echo "FAIL $name"; grep -E "error:" "$TMP/$name.log" | head -20; fail=1
  fi
}
run ios-simulator -project BoothBuddy.xcodeproj -scheme BoothBuddy -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
run ios-device    -project BoothBuddy.xcodeproj -scheme BoothBuddy -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
run macos-brain   -project BoothBuddy.xcodeproj -scheme BoothBrain -destination 'platform=macOS' build

if [ -n "$(git status --porcelain)" ]; then echo "FAIL build modified tracked files:"; git status --porcelain; fail=1; fi
[ $fail -eq 0 ] && echo "fresh-clone-check: PASS" || echo "fresh-clone-check: FAIL"
exit $fail
