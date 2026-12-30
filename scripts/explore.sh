#!/bin/bash
# temporary: are notifications still allowed after a rebuild, which has another signature?
cd "$(dirname "$0")/.."
codesign -dvvv dist/ShareThing.app 2>&1 | grep ^CDHash
BUILD_NUMBER=77 scripts/build.sh --universal >/dev/null 2>&1; codesign -dvvv dist/ShareThing.app 2>&1 | grep ^CDHash
scripts/smoke-test.sh "$1/rebuilt"
log show --last 2m --predicate 'process == "ShareThing" AND eventMessage CONTAINS "otifications a"' | tail -5
exit 0
