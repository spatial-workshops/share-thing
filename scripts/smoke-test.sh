#!/bin/bash
# Launches dist/ShareThing.app with itself as a collaborator and one unsent message,
# and checks that the message arrives. Then checks the pointer over things that can be clicked, that
# a message can be edited and deleted, that clicking the menu bar icon brings the window back, and that
# a message from someone else shows a notification that opens the window. Saves pictures of the screen
# in the given folder.
# The terminal needs permission to control the computer (Accessibility).
set -euo pipefail
cd "$(dirname "$0")/.."
pictures=${1:?usage: scripts/smoke-test.sh FOLDER}
data=$(mktemp -d)
contact=11111111-2222-3333-4444-555555555555
conversation=$data/conversations/$contact.jsonl
file=$data/files/$contact/99999997-2222-3333-4444-555555555555/notes.txt
ui=$(mktemp -d)/ui
swiftc -swift-version 5 scripts/ui.swift -o "$ui"

# Another copy of the app, which plays Ben. They have each other as collaborators.
ben=$(mktemp -d)
mkdir -p "$ben/conversations"
cat > "$ben/state.json" <<JSON
{"displayName": "Ben", "port": 9997, "blocked": [], "contacts": [
  {"id": "$contact", "name": "Me", "address": {"host": "localhost", "port": 9998}, "hasUnread": false}]}
JSON
cat > "$ben/conversations/$contact.jsonl" <<JSON
{"id":"88888888-2222-3333-4444-555555555555","order":1,"sentAt":788000000,"isMine":true,"body":{"text":{"_0":"Lunch at noon?"}},"state":{"waiting":{}}}
JSON

mkdir -p "$pictures" "$data/conversations"
cat > "$data/state.json" <<JSON
{"displayName": "Me", "port": 9998, "blocked": [], "contacts": [
  {"id": "$contact", "name": "Myself", "address": {"host": "localhost", "port": 9998}, "hasUnread": false},
  {"id": "22222222-2222-3333-4444-555555555555", "name": "Ben", "address": {"host": "localhost", "port": 9997}, "hasUnread": false}]}
JSON
mkdir -p "$(dirname "$file")"
echo "some notes" > "$file"
cat > "$conversation" <<JSON
{"id":"99999997-2222-3333-4444-555555555555","order":1,"sentAt":788000000,"isMine":true,"body":{"file":{"_0":{"name":"notes.txt","size":11}}},"state":{"waiting":{}}}
{"id":"99999998-2222-3333-4444-555555555555","order":2,"sentAt":788000000,"isMine":true,"body":{"text":{"_0":"https://example.com/workshop"}},"state":{"waiting":{}}}
{"id":"99999999-2222-3333-4444-555555555555","order":3,"sentAt":788000000,"isMine":true,"body":{"text":{"_0":"Hello from the smoke test"}},"state":{"waiting":{}}}
JSON

open -n dist/ShareThing.app --args --data-folder "$data"
trap 'pkill -f -- "--data-folder $data" || true; pkill -f -- "--data-folder $ben" || true' EXIT

fail() {
  screencapture -x "$pictures/failure.png" || true
  echo "$1" >&2
  exit 1
}

arrived=
for _ in $(seq 30); do
  if grep '"isMine":false' "$conversation" | grep -q Hello; then arrived=1; break; fi
  sleep 1
done
if [ -z "$arrived" ]; then
  cat "$conversation" >&2
  fail "The message didn't arrive."
fi
echo "The message arrived."
sleep 2
screencapture -x "$pictures/desktop.png" || true

# macOS asks this once for each app.
notifications=$(pgrep -f "NotificationCenter.app/Contents/MacOS" | head -1 || true)
if [ -n "$notifications" ] && "$ui" dump "$notifications" | grep -q "ShareThing.*Notifications"; then
  "$ui" hover "$notifications" "ShareThing" >/dev/null
  "$ui" click "$notifications" "Options"
  "$ui" click "$notifications" "Allow"
  echo "Allowed notifications."
fi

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
  osascript -e 'tell application "System Events" to return name of (first process whose frontmost is true)' >&2 || true
  fail "$1"
}

check_pointer() {
  local shape
  shape=$("$ui" hover "$pid" "$1")
  screencapture -x -C "$pictures/pointer-$2-${1//[^a-zA-Z]/}.png" || true
  if [ "$shape" != "$2" ]; then fail "The pointer over \"$1\" is \"$shape\" instead of \"$2\"."; fi
  echo "The pointer is right: $1."
}

# The window has to be in front.
"$ui" click "$pid" "Message Myself"
check_pointer "Filter messages" hand
check_pointer "Hello from" text
check_pointer "https://example.com/workshop" hand
check_pointer "Hello from" text
check_pointer "notes.txt" hand
check_pointer "Save As" hand
check_pointer "11 bytes" arrow
check_pointer "notes.txt" hand
check_pointer "Share a file" hand
check_pointer "notes.txt" hand
check_pointer "Message Myself" text
check_pointer "notes.txt" hand
check_pointer "Send" arrow

# Waits until the received copy of a message is in the conversation, or no longer is.
expect_copy() {
  local found
  for _ in $(seq 20); do
    found=
    if grep '"isMine":false' "$conversation" | grep -q "$2"; then found=1; fi
    if [ "$found" = "$1" ]; then return; fi
    sleep 0.5
  done
  cat "$conversation" >&2
  fail "The received copy is wrong: $2"
}

type_text() {
  osascript -e "tell application \"System Events\" to $1"
  sleep 1
}

"$ui" hover "$pid" "Hello from" >/dev/null
screencapture -x "$pictures/edit-toolbar.png" || true
"$ui" click "$pid" "Edit message"
type_text 'keystroke " (cancelled)"'
screencapture -x "$pictures/editing.png" || true
type_text 'key code 53'
if grep -q "(cancelled)" "$conversation"; then fail "Escape didn't cancel the edit."; fi
echo "Escape cancels an edit."
"$ui" hover "$pid" "Hello from" >/dev/null
"$ui" click "$pid" "Edit message"
type_text 'keystroke " (changed)"'
type_text 'keystroke return'
expect_copy 1 "Hello from the smoke test (changed)"
screencapture -x "$pictures/edited.png" || true
echo "An edit reached the other side."

copy=$data/files/$contact/66999997-2222-3333-4444-555555555555/notes.txt
[ -e "$file" ] && [ -e "$copy" ] || fail "The files are missing before deleting."
"$ui" hover "$pid" "notes.txt" >/dev/null
screencapture -x "$pictures/delete-toolbar.png" || true
"$ui" click "$pid" "Delete message"
sleep 1
screencapture -x "$pictures/delete-confirmation.png" || true
"$ui" click "$pid" "Delete Message"
expect_copy "" "notes.txt"
if grep -q "notes.txt" "$conversation" || [ -e "$file" ] || [ -e "$copy" ]; then fail "Something is left of the deleted message."; fi
screencapture -x "$pictures/deleted.png" || true
echo "Deleting removed the message and its file from both sides."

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

if [ -z "$notifications" ]; then
  echo "Skipped notifications, because Notification Center isn't running."
  exit
fi
app 'click (first button of window 1 whose subrole is "AXCloseButton")' >/dev/null
open -a Finder
expect "Finder didn't come to the front." "$in_back"
open -g -n dist/ShareThing.app --args --data-folder "$ben"
"$ui" find "$notifications" "Lunch at noon?" >/dev/null || fail "A message in the background didn't show a notification."
screencapture -x "$pictures/notification.png" || true
echo "A message in the background showed a notification."
pkill -f -- "--data-folder $ben"
sleep 1
"$ui" click "$notifications" "Lunch at noon?"
expect "Clicking the notification didn't bring the window back." "$in_front"
"$ui" find "$pid" "Message Ben" >/dev/null || fail "Clicking the notification didn't open the conversation."
screencapture -x "$pictures/desktop-after-notification.png" || true
echo "Clicking the notification opened the conversation."
