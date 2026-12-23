#!/bin/zsh
# Builds boothbrain and boothsmoke, boots the Brain in simulator mode, runs every smoke case, stops the Brain.
# BB_PORT_BASE (default 7700) moves every port so parallel checkouts never collide:
#   ws = base+77, http = base+78, mcp = base+79, simulators = (base+12300) + their offsets.
# The Brain gets a throwaway config + data dir, so the machine's real Booth Brain config is never read or written.
set -u
cd "${0:A:h}/.." || exit 1
PKG=Packages/BoothKit
BASE=${BB_PORT_BASE:-7700}
WS_PORT=$((BASE + 77))
HTTP_PORT=$((BASE + 78))
MCP_PORT=$((BASE + 79))
MCP_TOKEN=smoke-mcp-token-not-a-secret
SIM_BASE=$((BASE + 12300))

swift build --package-path "$PKG" --product boothbrain || exit 1
swift build --package-path "$PKG" --product boothsmoke || exit 1
BIN="$(swift build --package-path "$PKG" --show-bin-path)"

WORK="$(mktemp -d -t boothbrain-smoke)"
LOG="$WORK/brain.log"
# MCP is off by default and has no launch flag: turn it on in the throwaway config.
print -r -- "{\"mcp\":{\"enabled\":true,\"port\":$MCP_PORT,\"token\":\"$MCP_TOKEN\"}}" >"$WORK/config.json"
"$BIN/boothbrain" --sim --code 000000 --ptt-max 3 --port "$WS_PORT" --http-port "$HTTP_PORT" \
  --sim-port-base "$SIM_BASE" --config "$WORK/config.json" >"$LOG" 2>&1 &
BRAIN_PID=$!
cleanup() {
  kill "$BRAIN_PID" 2>/dev/null
  wait "$BRAIN_PID" 2>/dev/null
  rm -rf "$WORK"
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

"$BIN/boothsmoke" "${1:-all}" --host 127.0.0.1 --port "$WS_PORT" --http-port "$HTTP_PORT" --code 000000 \
  --mcp-port "$MCP_PORT" --mcp-token "$MCP_TOKEN"
STATUS=$?
if [[ $STATUS -ne 0 ]]; then
  echo "--- Brain log (last 40 lines) ---"
  tail -n 40 "$LOG"
fi
exit $STATUS
