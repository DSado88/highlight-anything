#!/bin/zsh
# Live round trip for Claude Code in a terminal: take a passage that is on screen in a
# running session, capture it, and check the saved highlight leads back to the message
# it came from. Usage: claude-code.sh WINDOW_TITLE_PART "passage visible on screen"
set -uo pipefail
cd "$(dirname "$0")/../.."
TITLE=${1:?window title part}
PASSAGE=${2:?passage visible in that window}
HL=build/hl
WORK=$(mktemp -d)
DB="$WORK/roundtrip.sqlite"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $1"; exit 1; }

CAPTURED=$($HL capture-visible --db "$DB" --title "$TITLE" --text "$PASSAGE") || fail "capture failed: $CAPTURED"
echo "captured: $CAPTURED"
[[ "$CAPTURED" == *"[claude-code, message]"* ]] || fail "expected a Claude Code highlight pinned to a message"
ID=${CAPTURED[1,8]}

RESOLVED=$($HL inspect --db "$DB" "$ID")
echo "$RESOLVED" | sed 's/^/resolved: /'
MARKED=$(echo "$RESOLVED" | sed -n 's/^marked: //p')
[[ -n "$MARKED" ]] || fail "the highlight did not resolve to a passage inside a message"
# The raw message keeps its markdown, so compare letters and digits only.
letters() { print -r -- "$1" | tr -cd '[:alnum:]'; }
[[ "$(letters "$MARKED")" == "$(letters "$PASSAGE")" ]] || fail "the marked passage is not the captured one"
echo "$RESOLVED" | grep -q "running as pid" || fail "the session was not recognised as running"
echo "PASS: the highlight leads back to its message in the running session"
