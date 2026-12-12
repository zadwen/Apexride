#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
xcodebuild -version
xcrun --sdk macosx swiftc -O Sources/Timing.swift Sources/Dynamics.swift Sources/Track.swift \
  Sources/Vehicle.swift Sources/AI.swift Sources/RaceCore.swift Tests/main.swift -o "$OUT/test"
"$OUT/test"
xcodebuild -project Apex.xcodeproj -target Apex -configuration Release \
  -sdk iphoneos ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  CONFIGURATION_BUILD_DIR="$OUT/apps" OBJROOT="$OUT/obj" build
mkdir "$OUT/Payload"
app="$OUT/Payload/Apex.app"
cp -R "$OUT/apps/Apex.app" "$app"
for model in Assets/*.scn Assets/*.usdz; do
  if [ -f "$model" ] && [ ! -e "$app/${model##*/}" ]; then cp "$model" "$app/"; fi
done
plutil -lint "$app/Info.plist"
# Check the actual compiled app, including icon metadata for both device families.
test -s "$app/Assets.car"
for icons in CFBundleIcons 'CFBundleIcons~ipad'; do
  name=$(/usr/libexec/PlistBuddy -c "Print :$icons:CFBundlePrimaryIcon:CFBundleIconName" "$app/Info.plist")
  test "$name" = AppIcon
  echo "$icons primary icon: $name"
done
for asset in Body_velocita.usdz Body_strada.usdz Body_solara.usdz Body_vanta.usdz Wheel.usdz Ridge.hdr Overcrest.m4a NightSector.m4a SaltLight.m4a; do
  test -s "$app/$asset"
done
test -x "$app/Apex"
lipo "$app/Apex" -verify_arch arm64
(cd "$OUT" && /usr/bin/zip -qr Apex.ipa Payload)
unzip -tq "$OUT/Apex.ipa"
cp "$OUT/Apex.ipa" Apex.ipa
