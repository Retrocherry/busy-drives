#!/bin/zsh
# Builds, signs and notarizes the app, then zips it as build/Busy-Drives.zip for a GitHub release.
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
zip="build/Busy-Drives.zip"
upload=$(mktemp -d); trap 'rm -rf "$upload"' EXIT

ditto -c -k --keepParent "$app" "$upload/upload.zip"
xcrun notarytool submit "$upload/upload.zip" --keychain-profile "$NOTARY_PROFILE" --wait | tee "$upload/notary.log"
grep -q "status: Accepted" "$upload/notary.log" || { echo "Apple did not accept the app." >&2; exit 1; }
xcrun stapler staple "$app"
spctl --assess --type execute --verbose=2 "$app"

rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
(cd build && shasum -a 256 Busy-Drives.zip | tee Busy-Drives.zip.sha256)
echo "Ready: $PWD/$zip"
