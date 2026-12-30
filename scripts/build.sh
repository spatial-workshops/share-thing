#!/bin/bash
# Builds dist/ShareThing.app.
#
#   scripts/build.sh              for this Mac's processor
#   scripts/build.sh --universal  for Apple silicon and Intel
#
# SIGN_IDENTITY  a certificate name from `security find-identity -v -p codesigning`.
#                Without it, the app is signed ad hoc and only suits this Mac.
# BUILD_NUMBER   overrides CFBundleVersion.
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
  "") architectures=("$(uname -m)") ;;
  --universal) architectures=(arm64 x86_64) ;;
  *) echo "usage: scripts/build.sh [--universal]" >&2; exit 2 ;;
esac

binaries=()
for architecture in "${architectures[@]}"; do
  options=(-c release --product ShareThing --triple "$architecture-apple-macosx13.0")
  swift build "${options[@]}"
  binaries+=("$(swift build "${options[@]}" --show-bin-path)/ShareThing")
done

app=dist/ShareThing.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/ShareThing"
cp App/Info.plist "$app/Contents/Info.plist"
cp -R App/Fonts "$app/Contents/Resources/Fonts"
if [ -n "${BUILD_NUMBER:-}" ]; then
  plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$app/Contents/Info.plist"
fi

iconset=$(mktemp -d)/AppIcon.iconset
mkdir "$iconset"
for size in 16 32 128 256 512; do
  sips -z $size $size App/AppIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) App/AppIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"

if [ -n "${SIGN_IDENTITY:-}" ]; then
  # Notarization requires the hardened runtime and a secure timestamp.
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$app"
else
  codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
echo "Built $app"
