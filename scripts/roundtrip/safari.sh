#!/bin/zsh
# Live round trip in Safari: select a passage, capture it, close the page, return, and
# check the passage is back on screen. Needs Accessibility permission for the terminal
# running it, so it is a local check and cannot run in hosted CI.
set -uo pipefail
cd "$(dirname "$0")/../.."
[[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

WORK=$(mktemp -d)
PORT=8765
BROWSER=com.apple.Safari
PASSAGE="The lighthouse keeper logged forty-two ships that winter, and every one of them reached harbour safely."
HL=build/hl
DB="$WORK/roundtrip.sqlite"
WAS_RUNNING=$(pgrep -x Safari >/dev/null && echo yes || echo no)

swiftc -O scripts/roundtrip/websel.swift -o "$WORK/websel" || exit 1
python3 -m http.server $PORT --bind 127.0.0.1 --directory scripts/roundtrip >/dev/null 2>&1 &
SERVER=$!
cleanup() {
  kill $SERVER 2>/dev/null
  [[ $WAS_RUNNING == no ]] && osascript -e 'tell application "Safari" to quit' 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT
fail() { echo "FAIL: $1"; exit 1; }
wait_for_page() {
  for _ in {1..40}; do
    [[ "$("$WORK/websel" title $BROWSER 2>/dev/null)" == *"Highlight Anything round trip"* ]] && return 0
    sleep 0.25
  done
  return 1
}

# A fresh address each run, so Safari cannot reuse a tab that is already scrolled.
PAGE="http://127.0.0.1:$PORT/page.html?run=$RANDOM$RANDOM"
open -a Safari "$PAGE"
wait_for_page || fail "test page did not open"
sleep 1

"$WORK/websel" visible $BROWSER "lighthouse keeper" >/dev/null && fail "passage is already on screen, so the test proves nothing"
"$WORK/websel" select $BROWSER "lighthouse keeper" || fail "could not select the passage"

CAPTURED=$($HL capture --db "$DB" --app $BROWSER) || fail "capture failed: $CAPTURED"
echo "captured: $CAPTURED"
[[ "$CAPTURED" == *"[browser, exact]"* ]] || fail "expected a browser highlight with exact precision"
[[ "$CAPTURED" == *"lighthouse keeper logged forty-two ships"* ]] || fail "captured text is not the passage"
ID=${CAPTURED[1,8]}

# Leave the page, then come back through the saved highlight.
open -a Safari "http://127.0.0.1:$PORT/websel.swift"
sleep 1.5
$HL open --db "$DB" "$ID" | sed 's/^/resolved: /'
wait_for_page || fail "returning did not reopen the page"
sleep 1.5
"$WORK/websel" visible $BROWSER "lighthouse keeper" || fail "the page reopened but the passage is not on screen"
echo "PASS: Safari returned to the passage"
