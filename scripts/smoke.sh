#!/bin/zsh
# Builds boothbrain and boothsmoke, boots the Brain in simulator mode, runs every smoke case, stops the Brain.
set -u
cd "${0:A:h}/.." || exit 1
PKG=Packages/BoothKit
HTTP_PORT=7778

swift build --package-path "$PKG" --product boothbrain || exit 1
swift build --package-path "$PKG" --product boothsmoke || exit 1
BIN="$(swift build --package-path "$PKG" --show-bin-path)"

LOG="$(mktemp -t boothbrain-smoke)"
"$BIN/boothbrain" --sim --code 000000 --ptt-max 3 >"$LOG" 2>&1 &
BRAIN_PID=$!
cleanup() {
  kill "$BRAIN_PID" 2>/dev/null
  wait "$BRAIN_PID" 2>/dev/null
}
trap cleanup EXIT INT TERM

ready=0
for _ in {1..30}; do
  if ! kill -0 "$BRAIN_PID" 2>/dev/null; then break; fi
  if curl -fs "http://127.0.0.1:$HTTP_PORT/health" >/dev/null 2>&1; then ready=1; break; fi
  sleep 0.5
done
if [[ $ready -ne 1 ]]; then
  echo "FAIL: Brain did not answer /health within 15 s. Brain log:"
  cat "$LOG"
  exit 1
fi

"$BIN/boothsmoke" all --host 127.0.0.1 --port 7777 --http-port "$HTTP_PORT" --code 000000
STATUS=$?
if [[ $STATUS -ne 0 ]]; then
  echo "--- Brain log (last 40 lines) ---"
  tail -n 40 "$LOG"
fi
rm -f "$LOG"
exit $STATUS
