#!/bin/bash
# Runs one protocol property on both implementations.
# Usage: verify/run.sh <property> [repo-root]   (repo-root lets a seeded copy be checked)
set -uo pipefail
P="$1"; ROOT="${2:-$(cd "$(dirname "$0")/.." && pwd)}"
SDK="${SDKROOT:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
case "$P" in
  roundtrip)    S="frame round trip 0..1MiB";         K="frameRoundTripAcrossSizes" ;;
  tamper)       S="tampered frame rejected";          K="tamperedFrameIsRejected" ;;
  replay)       S="replayed frame rejected";          K="replayIsRejected" ;;
  wrongsecret)  S="wrong secret cannot talk";         K="wrongSecretCannotTalk" ;;
  vectors)      S="matches vector";                   K="derivedValuesMatchVectors" ;;
  *) echo "unknown property $P"; exit 2 ;;
esac
cd "$ROOT/mac" && SDKROOT="$SDK" swift build --product tandem-selftest >/dev/null 2>&1
OUT="$(SDKROOT="$SDK" swift run -q tandem-selftest 2>/dev/null | grep -F "$S")"
echo "swift: $OUT"
if [ -z "$OUT" ] || echo "$OUT" | grep -q '^FAIL'; then echo "FAIL swift $P"; SW=1; else SW=0; fi
if [ "${SKIP_KOTLIN:-0}" = "1" ]; then KT=0; else
  cd "$ROOT/android" && ./gradlew -q :app:testDebugUnitTest --tests "io.tandem.android.CryptoTest.$K" >/tmp/tandem-kt-$P.log 2>&1 && { echo "kotlin: ok $K"; KT=0; } || { echo "FAIL kotlin $P"; KT=1; }
fi
[ $SW -eq 0 ] && [ $KT -eq 0 ] && echo "PASS $P" || exit 1
