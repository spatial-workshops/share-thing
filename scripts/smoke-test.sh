#!/bin/bash
# Launches dist/ShareThing.app with itself as a collaborator and one unsent message,
# and checks that the message arrives. Saves a picture of the screen in the given folder.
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
for _ in $(seq 30); do
  if grep -q '"isMine":false' "$conversation"; then
    sleep 2
    screencapture -x "$pictures/desktop.png" || true
    echo "The message arrived."
    exit
  fi
  sleep 1
done
screencapture -x "$pictures/desktop.png" || true
echo "The message didn't arrive." >&2
cat "$conversation" >&2
exit 1
