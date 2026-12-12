#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
xcodebuild -version
xcrun --sdk macosx swiftc Sources/Timing.swift Tests/main.swift -o "$OUT/test"
"$OUT/test"
xcodebuild -project Apex.xcodeproj -target Apex -configuration Release \
  -sdk iphoneos ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  CONFIGURATION_BUILD_DIR="$OUT/apps" OBJROOT="$OUT/obj" build
mkdir "$OUT/Payload"
app="$OUT/Payload/Apex.app"
cp -R "$OUT/apps/Apex.app" "$app"
for model in car.scn track.scn car.usdz track.usdz; do
  if [ -f "Assets/$model" ]; then cp "Assets/$model" "$app/"; fi
done
plutil -lint "$app/Info.plist"
test -x "$app/Apex"
lipo -verify_arch arm64 "$app/Apex"
(cd "$OUT" && /usr/bin/zip -qr Apex.ipa Payload)
unzip -tq "$OUT/Apex.ipa"
cp "$OUT/Apex.ipa" Apex.ipa
