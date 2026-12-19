#!/bin/sh
# Builds build/Sift.app and runs the self-test.
set -e
cd "$(dirname "$0")"
APP=build/Sift.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -parse-as-library Sources/*.swift -o "$APP/Contents/MacOS/Sift"
cp Info.plist "$APP/Contents/"
# Icon: icon.swift draws the 1024px PNG, sips makes the sizes, iconutil packs them
I=build/Sift.iconset; rm -rf "$I"; mkdir -p "$I" "$APP/Contents/Resources"
swiftc icon.swift -o build/mkicon && build/mkicon "$I/icon_512x512@2x.png"
for n in 16 32 128 256 512; do
  sips -z $n $n "$I/icon_512x512@2x.png" --out "$I/icon_${n}x${n}.png" >/dev/null
  [ $n = 512 ] || sips -z $((n*2)) $((n*2)) "$I/icon_512x512@2x.png" --out "$I/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$I" -o "$APP/Contents/Resources/Sift.icns"
# Signed with the Apple Development certificate when there is one, so folder-access grants survive rebuilds
ID=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force -s "${ID:--}" "$APP"
"$APP/Contents/MacOS/Sift" --selftest "$@"

# Install the fresh build in Applications
# Copied next to it first and swapped in, so the taskbar never catches a half-copied app (it showed a blank icon)
rm -rf "/Applications/.Sift.new" && ditto "$APP" "/Applications/.Sift.new" && rm -rf "/Applications/Sift.app" && mv "/Applications/.Sift.new" "/Applications/Sift.app"
