#!/bin/bash
# temporary
set -uo pipefail
cd "$(dirname "$0")/.."
out=$1; mkdir -p "$out"
ui=$(mktemp -d)/ui; swiftc -swift-version 5 scripts/ui.swift -o "$ui" || exit 1
data=$(mktemp -d); mkdir -p "$data/conversations"
contact=11111111-2222-3333-4444-555555555555; conv=$data/conversations/$contact.jsonl
echo "{\"displayName\":\"Me\",\"port\":9998,\"blocked\":[],\"contacts\":[{\"id\":\"$contact\",\"name\":\"Myself\",\"address\":{\"host\":\"localhost\",\"port\":9998},\"hasUnread\":false}]}" > "$data/state.json"
file=33333333-2222-3333-4444-555555555555
echo '{"id":"99999999-2222-3333-4444-555555555555","order":1,"sentAt":788000000,"isMine":true,"body":{"text":{"_0":"Hello plain"}},"state":{"waiting":{}}}
{"id":"99999998-2222-3333-4444-555555555555","order":2,"sentAt":788000001,"isMine":true,"body":{"text":{"_0":"https://example.com/workshop"}},"state":{"waiting":{}}}
{"id":"99999997-2222-3333-4444-555555555555","order":3,"sentAt":788000002,"isMine":true,"body":{"file":{"_0":{"name":"notes.txt","size":11}}},"state":{"waiting":{}}}' > "$conv"
mkdir -p "$data/files/$contact/99999997-2222-3333-4444-555555555555"; printf 'some notes\n' > "$data/files/$contact/99999997-2222-3333-4444-555555555555/notes.txt"
run() { open "$@" -n dist/ShareThing.app --args --data-folder "$data" --link-mode "${mode:-A}"; sleep 5; pid=$(pgrep -f -- "--data-folder $data" | head -1); echo "pid $pid"; }
nc() { pgrep -f "NotificationCenter.app/Contents/MacOS" | head -1; }
shot() { screencapture -x -C "$out/$1.png"; }
sw_vers
ps ax | grep -i notif; ls /System/Library/LaunchAgents | grep -i notif
launchctl print-disabled gui/$(id -u) | grep -i notif
launchctl enable gui/$(id -u)/com.apple.notificationcenterui.agent
for p in /System/Library/LaunchAgents/com.apple.notificationcenterui*.plist; do launchctl bootstrap gui/$(id -u) $p; done
sleep 1; [ -z "$(nc)" ] && open /System/Library/CoreServices/NotificationCenter.app; sleep 3; echo "nc $(nc)"
run; shot 1-prompt; "$ui" hover "$(nc)" ShareThing; shot 1-prompt-hover; "$ui" dump "$(nc)" | grep -v AXMenu; "$ui" click "$(nc)" Options; sleep 1; shot 1-options; "$ui" dump "$(nc)" | grep -v AXMenu; "$ui" click "$(nc)" Allow; sleep 1; shot 1-allowed
echo "--- NC"; "$ui" dump "$(nc)" | grep -v AXMenu
echo "nc $(nc)"
for t in "Add a collaborator" "Send" "Filter messages" "Myself, " "Hello plain" "https://example.com/workshop" "Hello plain" "notes.txt" "Save As" "Message Myself"; do echo "HOVER [$t] $("$ui" hover "$pid" "$t" 2>&1)"; shot "hover-${t//[^a-zA-Z]/}"; done
for mode in A B C D E F G H; do pkill -f -- "--data-folder $data"; sleep 1; run >/dev/null; echo "LINK $mode $("$ui" hover "$pid" "https://example.com/workshop" 2>&1)"; done; mode=A
log show --last 3m --predicate 'process == "ShareThing" AND eventMessage CONTAINS "LINKTEST"' | cut -c1-250 | tail -80
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true'; sleep 3; shot 2-dark
deliver() { pkill -f -- "--data-folder $data"; sleep 2; open -a Finder; sleep 2; echo "{\"id\":\"$2\",\"order\":$3,\"sentAt\":788000005,\"isMine\":true,\"body\":{\"text\":{\"_0\":\"$1\"}},\"state\":{\"waiting\":{}}}" >> "$conv"; run -g; "$ui" dump "$(nc)" | grep -v AXMenu; shot "deliver-$3"; }
deliver "Arrived in the background" 88888888-2222-3333-4444-555555555555 20
"$ui" click "$(nc)" "Arrived in"; sleep 3; shot 5-clicked
osascript -e 'tell application "System Events" to return name of (first process whose frontmost is true)'
# A rebuild has another signature.
codesign -dvvv dist/ShareThing.app 2>&1 | grep CDHash
BUILD_NUMBER=77 scripts/build.sh --universal >/dev/null 2>&1; codesign -dvvv dist/ShareThing.app 2>&1 | grep CDHash
deliver "Arrived after a rebuild" 77777777-2222-3333-4444-555555555555 40
log show --last 6m --predicate 'process == "ShareThing" AND eventMessage CONTAINS[c] "notification"' 2>/dev/null | tail -20
log show --last 6m --predicate 'process == "usernoted" AND eventMessage CONTAINS[c] "sharething"' 2>/dev/null | tail -20
pkill -f -- "--data-folder $data"; exit 0
