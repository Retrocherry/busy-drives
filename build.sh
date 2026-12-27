#!/bin/zsh
# Builds build/Busy Drives.app for Apple silicon and Intel.
# Needs Xcode or its command line tools (xcode-select --install).
#
# Signed for this Mac only by default. To sign with your own certificate:
#   SIGN_IDENTITY="Developer ID Application: …" ./build.sh
set -euo pipefail
cd "${0:A:h}"
identity="${SIGN_IDENTITY:--}"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
app="$work/Busy Drives.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$work/AppIcon.iconset" build

# Compile everything at once, and stop if any part fails.
jobs=()
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$arch-apple-macos14.0" Sources/*.swift -o "$work/BusyDrives-$arch" & jobs+=($!)
done
swiftc Tools/make_icon.swift -o "$work/make_icon" & jobs+=($!)
for job in $jobs; do wait $job; done
lipo -create "$work"/BusyDrives-{arm64,x86_64} -output "$app/Contents/MacOS/BusyDrives"

"$work/make_icon" "$work/icon.png"
# No 16 or 32 pixel versions: recent macOS puts a gray plate behind those, but shrinks larger ones cleanly.
icon() { sips -z $1 $1 "$work/icon.png" --out "$work/AppIcon.iconset/$2" >/dev/null; } # <pixels> <file name>
icon 64 icon_32x32@2x.png
for s in 128 256 512; do
  icon $s "icon_${s}x${s}.png"
  icon $((s*2)) "icon_${s}x${s}@2x.png"
done
iconutil -c icns "$work/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
cp Info.plist "$app/Contents/Info.plist"

if [[ "$identity" == "-" ]]; then
  codesign --force --sign - "$app"
else
  codesign --force --options runtime --timestamp --sign "$identity" "$app"
fi
codesign --verify --strict "$app"
rm -rf "build/Busy Drives.app"
ditto "$app" "build/Busy Drives.app"
echo "Built $PWD/build/Busy Drives.app"
