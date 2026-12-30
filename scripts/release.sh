#!/bin/bash
# Builds, signs, and notarizes dist/ShareThing.zip, ready to give to other people.
#
# SIGN_IDENTITY   "Developer ID Application: Your Name (TEAMID)"
# NOTARY_PROFILE  the name given to `xcrun notarytool store-credentials`
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SIGN_IDENTITY:?Set SIGN_IDENTITY. See the README.}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE. See the README.}"

SIGN_IDENTITY="$SIGN_IDENTITY" scripts/build.sh --universal
app=dist/ShareThing.app
zip=dist/ShareThing.zip
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
# Exits with an error if Apple rejects the app.
xcrun notarytool submit "$zip" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$app"
spctl --assess --type execute --verbose "$app"
# Zip again, so that the copy people get has the ticket attached.
rm "$zip"
ditto -c -k --keepParent "$app" "$zip"
echo "Ready to share: $zip"
