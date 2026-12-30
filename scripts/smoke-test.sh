#!/bin/bash
# Launches dist/ShareThing.app with itself as a collaborator and one unsent message,
# and checks that the message arrives. Then checks that clicking the menu bar icon brings the
# window back. Saves pictures of the screen in the given folder.
# The terminal needs permission to control the computer (Accessibility).
set -euo pipefail
cd "$(dirname "$0")/.."
pictures=${1:?usage: scripts/smoke-test.sh FOLDER}
data=$(mktemp -d)
contact=11111111-2222-3333-4444-555555555555
conversation=$data/conversations/$contact.jsonl

mkdir -p "$pictures" "$data/conversations"
cat > "$data/state.json" <<JSON
{"displayName": "Me", "port": 9998, "blocked": [], "contacts": [
  {"id": "$contact", "name": "Myself", "address": {"host": "localhost", "port": 9998}, "hasUnread": false}]}
JSON
cat > "$conversation" <<JSON
{"id":"99999999-2222-3333-4444-555555555555","order":1,"sentAt":788000000,"isMine":true,"body":{"text":{"_0":"Hello from the smoke test"}},"state":{"waiting":{}}}
JSON

open -n dist/ShareThing.app --args --data-folder "$data"
trap 'pkill -f -- "--data-folder $data" || true' EXIT

fail() {
  screencapture -x "$pictures/failure.png" || true
  echo "$1" >&2
  exit 1
}

arrived=
for _ in $(seq 30); do
  if grep -q '"isMine":false' "$conversation"; then arrived=1; break; fi
  sleep 1
done
if [ -z "$arrived" ]; then
  cat "$conversation" >&2
  fail "The message didn't arrive."
fi
echo "The message arrived."
sleep 2
screencapture -x "$pictures/desktop.png" || true

# Runs one AppleScript command on the app that this script launched.
pid=$(pgrep -f -- "--data-folder $data" | head -1)
app() {
  osascript -e "tell application \"System Events\" to tell (first process whose unix id is $pid) to $1"
}
in_front='return frontmost and visible and (count of (windows whose value of attribute "AXMinimized" is false)) is 1'
in_back='return (not frontmost) and (frontmost of application process "Finder" of application "System Events")'

# Waits for a condition to be true.
expect() {
  for _ in $(seq 20); do
    if [ "$(app "$2")" = true ]; then return; fi
    sleep 0.5
  done
  echo "frontmost, visible, windows, minimized:" >&2
  app 'return {frontmost, visible, count of windows, value of attribute "AXMinimized" of windows}' >&2 || true
  osascript -e 'tell application "System Events" to return "in front: " & name of first process whose frontmost is true' >&2 || true
  fail "$1"
}

# Puts the window away with one command, then clicks the menu bar icon.
check_icon() {
  local state=$1 command=$2
  app "$command" >/dev/null
  sleep 1
  open -a Finder
  expect "Finder didn't come to the front ($state)." "$in_back"
  app 'click menu bar item 1 of menu bar 2' >/dev/null
  expect "The menu bar icon didn't bring the window back ($state)." "$in_front"
  echo "The menu bar icon works: $state."
}

check_icon "behind another app" 'return true'
check_icon "hidden" 'set visible to false'
check_icon "minimized" 'set value of attribute "AXMinimized" of window 1 to true'
check_icon "closed" 'click (first button of window 1 whose subrole is "AXCloseButton")'
screencapture -x "$pictures/desktop-after-menu-bar.png" || true
