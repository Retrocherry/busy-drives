#!/bin/zsh
# Puts an app in a disk image with a "drag into Applications" window.
#
# Usage: ./make_dmg.sh <app> <output.dmg>
#
# Where the icons sit is saved in Tools/dmg-layout.DS_Store. To change it, edit the numbers
# below and run with ARRANGE=1, which has Finder lay the window out again.
set -euo pipefail
cd "${0:A:h}"
app="$1" output="$2" name="Busy Drives" layout="Tools/dmg-layout.DS_Store"
work=$(mktemp -d /private/tmp/busy-drives-dmg.XXXXXX)
volume=""
trap '[[ -n "$volume" ]] && hdiutil detach -quiet "$volume" || true; rm -rf "$work"' EXIT

files="$work/files"
mkdir -p "$files/.background"
ditto "$app" "$files/$name.app"
ln -s /Applications "$files/Applications"
swiftc Tools/make_dmg_background.swift -o "$work/draw"
"$work/draw" Tools/brushed-metal.webp "$work/background.png" 1
"$work/draw" Tools/brushed-metal.webp "$work/background@2x.png" 2
tiffutil -cathidpicheck "$work/background.png" "$work/background@2x.png" -out "$files/.background/background.tiff" 2>/dev/null

if [[ -n "${ARRANGE:-}" ]]; then
  hdiutil create -quiet -volname "$name" -srcfolder "$files" -fs HFS+ -format UDRW "$work/arrange.dmg"
  volume=$(hdiutil attach -noautoopen "$work/arrange.dmg" 2>/dev/null | awk -F'\t' '/\/Volumes\// {print $NF}')
  osascript - "${volume:t}" <<'END'
on run {diskName}
  tell application "Finder"
    tell disk diskName
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set pathbar visible of container window to false
      set bounds of container window to {300, 200, 960, 652}
      set options to icon view options of container window
      set arrangement of options to not arranged
      set icon size of options to 128
      set text size of options to 14
      set background picture of options to file ".background:background.tiff"
      set position of item "Busy Drives.app" to {170, 195}
      set position of item "Applications" to {490, 195}
      update without registering applications
      delay 1
      close
    end tell
  end tell
end run
END
  for try in {1..20}; do [[ -s "$volume/.DS_Store" ]] && break; sleep 0.5; done
  sync; sleep 1
  cp "$volume/.DS_Store" "$layout"
  hdiutil detach -quiet "$volume"; volume=""
fi

cp "$layout" "$files/.DS_Store"
cp "$app/Contents/Resources/AppIcon.icns" "$files/.VolumeIcon.icns"
hdiutil create -quiet -volname "$name" -srcfolder "$files" -fs HFS+ -format UDRW "$work/full.dmg"
volume="$work/volume"
hdiutil attach -quiet -nobrowse -mountpoint "$volume" "$work/full.dmg" 2>/dev/null
SetFile -a C "$volume" # Shows that icon for the disk.
hdiutil detach -quiet "$volume"; volume=""
rm -f "$output"
hdiutil convert -quiet "$work/full.dmg" -format UDZO -imagekey zlib-level=9 -o "$output"
echo "Built $output"
