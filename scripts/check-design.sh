#!/bin/bash
# Keeps Booth Buddy on the look it shares with Sound Buddy and Screen Buddy:
#   1. BuddyTokens.swift is exactly as generated in on-par/sound-buddy (its first line holds the checksum of the rest).
#   2. No screen has a hard-coded colour; colours live in BoothDesign.
set -u
cd "$(dirname "$0")/.." || exit 1
SOURCES=Packages/BoothKit/Sources
TOKENS=$SOURCES/BoothDesign/BuddyTokens.swift
STATUS=0

want=$(head -n 1 "$TOKENS" | sed -n 's/.*sha256:\([0-9a-f]\{64\}\).*/\1/p')
got=$(tail -n +2 "$TOKENS" | shasum -a 256 | cut -d ' ' -f 1)
if [[ -z $want || $want != "$got" ]]; then
  echo "FAIL: $TOKENS was edited by hand. Change the tokens in on-par/sound-buddy (packages/design-tokens) and copy the generated file here."
  STATUS=1
fi

if grep -rnE 'Color\(hex: 0x|(^|[^G])Color\(red:' --include='*.swift' "$SOURCES" Apps | grep -v "^$SOURCES/BoothDesign/"; then
  echo "FAIL: hard-coded colours above. Use Theme.Palette or ConsoleTone, or add the colour to BoothDesign."
  STATUS=1
fi

[[ $STATUS -eq 0 ]] && echo "design check passed"
exit $STATUS
