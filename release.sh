#!/bin/zsh
# Builds, signs and notarizes the app, then packs it for a GitHub release:
#   build/Busy-Drives.dmg  what people download
#   build/Busy-Drives.zip  what the app itself downloads to update
#
# Needs a "Developer ID Application" certificate and a saved notary login:
#   xcrun notarytool store-credentials <profile>
#
# Usage: NOTARY_PROFILE=<profile> ./release.sh
set -euo pipefail
cd "${0:A:h}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to the name of your saved notary login}"
# The certificate's fingerprint, so no name needs to be written here.
SIGN_IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')}"
[[ -n "$SIGN_IDENTITY" ]] || { echo "No Developer ID Application certificate found." >&2; exit 1; }
export SIGN_IDENTITY

./build.sh
app="build/Busy Drives.app"
zip="build/Busy-Drives.zip" dmg="build/Busy-Drives.dmg"
upload=$(mktemp -d); trap 'rm -rf "$upload"' EXIT

notarize() { # <file to upload> <app or disk image to attach the result to>
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait | tee "$upload/notary.log"
  grep -q "status: Accepted" "$upload/notary.log" || { echo "Apple did not accept ${2:t}." >&2; exit 1; }
  xcrun stapler staple "$2"
}

ditto -c -k --keepParent "$app" "$upload/upload.zip"
notarize "$upload/upload.zip" "$app"
spctl --assess --type execute --verbose=2 "$app"

rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
./make_dmg.sh "$app" "$dmg"
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$dmg"
notarize "$dmg" "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"

(cd build && shasum -a 256 Busy-Drives.dmg Busy-Drives.zip | tee SHA256.txt)
echo "Ready: $PWD/$dmg and $PWD/$zip"
# Copies already out there look for this tag and the zip's name when they check for updates.
echo "Publish it as v$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"), with both files under these names"
